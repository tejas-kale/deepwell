import SwiftUI
import DeepwellNarration

/// iPhone tab / iPad sidebar row (ticket 16): the tagging model, the Listen model and voice (ticket 17 plays with
/// these) and the synced keys (set or not, never shown in full). Models and voice are per device for now.
/// Apple's settings pattern: one summary row per setting that drills into a detail screen; no editing in the root list.
struct SettingsScreen: View {
    @Environment(MobileAppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                Picker("Model", selection: $settings.taggingModel) {
                    ForEach(MobileSettings.taggingModels, id: \.1) { name, id in Text(name).tag(id) }
                    if !MobileSettings.taggingModels.contains(where: { $0.1 == settings.taggingModel }) {
                        Text(settings.taggingModel).tag(settings.taggingModel)
                    }
                }
                .pickerStyle(.navigationLink)
            } header: {
                Text("Tagging")
            } footer: {
                if let status = latestStatus { Text(status).lineLimit(1) }
            }

            Section("Listen") {
                NavigationLink {
                    VoiceScreen()
                } label: {
                    LabeledContent("Voice", value: VoiceScreen.summary(settings.narration))
                }
            }

            Section {
                KeyRow(title: "Anthropic", prompt: "sk-ant-…", use: "Used to tag what you save and to build the weekly menu.", account: settings.anthropic)
                KeyRow(title: "OpenRouter", prompt: "sk-or-…", use: "Used for Listen and Kindle cover art.", account: settings.openRouter)
                KeyRow(title: "Gemini", prompt: "AIza…", use: "Used for Listen with Gemini voices.", account: settings.gemini)
            } header: {
                Text("API keys")
            } footer: {
                Text("Keys sync through iCloud Keychain, so your Mac has them too.")
            }
        }
        .navigationTitle("Settings")
        .onAppear { settings.reloadKeys() }
    }

    /// The more recent of the capture and tagging results; nil when neither has happened yet.
    private var latestStatus: String? {
        let candidates: [(String, Date)] = [
            app.captureStatus.flatMap { s in app.captureStatusDate.map { (s, $0) } },
            app.tagger.lastStatus.flatMap { s in app.tagger.lastStatusDate.map { (s, $0) } },
        ].compactMap { $0 }
        return candidates.max { $0.1 < $1.1 }?.0
    }
}

// MARK: - Listen

/// The models from `NarrationSettings.voicesByModel` as sections with their voices as checkmark rows; picking a voice
/// sets both model and voice. A voice that isn't listed for the current model shows as selected under Custom.
private struct VoiceScreen: View {
    @Environment(MobileAppModel.self) private var app

    var body: some View {
        let settings = app.settings
        Form {
            ForEach(NarrationSettings.voicesByModel, id: \.model) { entry in
                Section(entry.name) {
                    ForEach(entry.voices, id: \.self) { voice in
                        Button {
                            settings.narration = NarrationSettings(model: entry.model, voice: voice)
                        } label: {
                            CheckRow(title: Self.voiceName(voice),
                                     checked: settings.narration.model == entry.model && settings.narration.voice == voice)
                        }
                    }
                }
            }
            Section {
                NavigationLink {
                    CustomVoiceScreen()
                } label: {
                    LabeledContent("Custom…") {
                        if Self.isCustom(settings.narration) {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// "<voice name> · <model name>" for the root row.
    static func summary(_ n: NarrationSettings) -> String {
        let model = NarrationSettings.voicesByModel.first { $0.model == n.model }?.name ?? n.model
        return "\(voiceName(n.voice)) · \(model)"
    }

    /// "en-US-Harper:MAI-Voice-2" reads as "en-US-Harper"; Gemini voice names are already short.
    static func voiceName(_ voice: String) -> String { voice.components(separatedBy: ":").first ?? voice }

    static func isCustom(_ n: NarrationSettings) -> Bool {
        !NarrationSettings.voicesByModel.contains { $0.model == n.model && $0.voices.contains(n.voice) }
    }
}

private struct CustomVoiceScreen: View {
    @Environment(MobileAppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                TextField("Voice ID", text: $settings.narration.voice)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: {
                Text("Any OpenRouter or Gemini speech voice ID for the current model.")
            }
        }
        .navigationTitle("Custom Voice")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CheckRow: View {
    let title: String
    let checked: Bool

    var body: some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            if checked { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - API keys

/// Root row: a green checkmark when set, "Add" when not; opens the key's detail screen.
private struct KeyRow: View {
    let title: String
    let prompt: String
    let use: String
    let account: KeyAccount

    var body: some View {
        NavigationLink {
            KeyDetailScreen(title: title, prompt: prompt, use: use, account: account)
        } label: {
            LabeledContent(title) {
                if account.hasKey {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel("Set")
                } else {
                    Text("Add").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Set: the masked hint, "Replace key…" and a separate Remove (behind a confirmation). Not set: a secure field.
/// Save lives in the navigation bar; after a successful save the screen pops back to Settings.
private struct KeyDetailScreen: View {
    let title: String
    let prompt: String
    let use: String
    let account: KeyAccount
    @Environment(\.dismiss) private var dismiss
    @State private var replacing = false
    @State private var draft = ""
    @State private var confirmRemove = false
    @State private var error: String?

    private var entering: Bool { replacing || !account.hasKey }
    private var draftIsEmpty: Bool { draft.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Form {
            Section {
                if account.hasKey {
                    LabeledContent("Key") {
                        Text(account.hint ?? "Set").font(.body.monospaced()).foregroundStyle(.secondary)
                    }
                    if !replacing {
                        Button("Replace key…") { replacing = true }
                    }
                }
                if entering {
                    SecureField("API key", text: $draft, prompt: Text(prompt))
                        .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { if !draftIsEmpty { save() } }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } footer: {
                Text(use)
            }

            if account.hasKey {
                Section {
                    Button("Remove key", role: .destructive) { confirmRemove = true }
                        .frame(maxWidth: .infinity)
                } footer: {
                    Text("Removes it from all your devices.")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(replacing)
        .toolbar {
            if replacing {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { replacing = false; draft = ""; error = nil }
                }
            }
            if entering {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(draftIsEmpty)
                }
            }
        }
        .confirmationDialog("Remove the \(title) key from all your devices?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                do { try account.remove(); error = nil } catch { self.error = "Keychain error: \(error.localizedDescription)" }
            }
        } message: {
            Text("It is an iCloud Keychain item, so your Mac loses it too.")
        }
    }

    private func save() {
        do {
            try account.save(draft)
            draft = ""; replacing = false; error = nil
            dismiss()
        } catch {
            self.error = "Keychain error: \(error.localizedDescription)"
        }
    }
}
