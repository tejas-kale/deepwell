import DeepwellMenu
import DeepwellModel
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct NewFocusButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(ManualFocusSheetActions.newFocusTitle, systemImage: ManualFocusSheetActions.newFocusSymbol, action: action)
            .disabled(!enabled)
    }
}

struct ManualFocusBanner: View {
    let session: FocusSession
    @Binding var reviewing: Bool

    var body: some View {
        if session.snapshot?.needsFocusAttention == true, let snapshot = session.snapshot {
            VStack(alignment: .leading, spacing: 4) {
                if snapshot.hasUnavailableVersions {
                    Text("Some Current Focus versions are unavailable.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if snapshot.offersResolveFocusChanges {
                    Button("Resolve Focus Changes", systemImage: "exclamationmark.circle") { reviewing = true }
                }
            }
            .disabled(session.isSaving)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    func manualFocusSheets(
        draft: Binding<ManualFocusDraft?>,
        reviewing: Binding<Bool>,
        session: FocusSession,
        items: @escaping () -> [Item],
        sizing: @escaping () -> FocusSizing,
        onSaved: @escaping () -> Void = {}
    ) -> some View {
        sheet(item: draft) { draft in
            ManualFocusEditor(draft: draft, items: items, sizing: sizing,
                              hasActiveFocus: session.snapshot?.queue != nil) { draft in
                try await session.save(draft, sizing: sizing())
                onSaved()
            }
        }
        .sheet(isPresented: reviewing) {
            FocusConflictView(session: session, onSaved: onSaved)
        }
    }
}

private struct ManualFocusEditor: View {
    @State var draft: ManualFocusDraft
    let items: () -> [Item]
    let sizing: () -> FocusSizing
    let hasActiveFocus: Bool
    let save: (ManualFocusDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var search = ""
    @State private var saveState = ManualFocusSaveState()

    var body: some View {
        let limits = sizing()
        let preview = ManualFocusPreview.evaluate(draft, items: items(), sizing: limits)
        let actions = ManualFocusSheetActions(
            device: manualFocusDevice(),
            purpose: draft.isEditing ? .edit : .create,
            problems: preview.problems,
            saving: saveState.saving
        )
        NavigationStack {
            List {
                Section("Title") {
                    TextField("Title", text: $draft.title)
                        .accessibilityLabel("Title")
                }
                if let notice = ManualFocusCopy.replacementNotice(hasActiveFocus: hasActiveFocus, isEditing: draft.isEditing) {
                    Section {
                        Text(notice).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Section("Captures") {
                    ForEach(preview.rows) { row in captureRow(row) }
                    Button { adding.toggle() } label: {
                        Label("Add Captures", systemImage: adding ? "chevron.down" : "plus")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(adding ? .isSelected : [])
                    if adding {
                        TextField("Search titles and tags", text: $search)
                            .accessibilityLabel("Search titles and tags")
                        let matches = ManualFocusSearch.matching(preview.candidates, query: search)
                            .filter { !draft.itemIDs.contains($0.id) }
                        if matches.isEmpty {
                            Text("No eligible captures").foregroundStyle(.secondary)
                        }
                        ForEach(matches, id: \.id) { capture in
                            Button { draft.itemIDs.append(capture.id) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(capture.title)
                                        Text("\(capture.minutes) min left").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle")
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ManualFocusSearch.addLabel(for: capture))
                        }
                    }
                }
            }
            .navigationTitle(actions.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if !actions.usesBottomActionRow {
                    let buttons = actionButtons(actions)
                    ToolbarItem(placement: .cancellationAction) { buttons.cancel }
                    ToolbarItem(placement: .confirmationAction) { buttons.confirm }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                budgetBar(preview, limits: limits, actions: actions)
            }
            .disabled(saveState.saving)
        }
        .interactiveDismissDisabled(saveState.saving)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 470)
        #endif
    }

    private func captureRow(_ row: ManualFocusPreview.Row) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(row.title)
                if let minutes = row.remainingMinutes {
                    Text(row.status == .done ? "Completed" : "\(minutes) min left")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { move(row.id, by: -1) } label: { Image(systemName: "arrow.up") }
                .accessibilityLabel("Move \(row.title) up")
                .disabled(row.id == draft.itemIDs.first)
            Button { move(row.id, by: 1) } label: { Image(systemName: "arrow.down") }
                .accessibilityLabel("Move \(row.title) down")
                .disabled(row.id == draft.itemIDs.last)
            Button(role: .destructive) { draft.itemIDs.removeAll { $0 == row.id } } label: {
                Image(systemName: "minus.circle")
            }
            .accessibilityLabel("Remove \(row.title)")
        }
        .buttonStyle(.borderless)
    }

    private func budgetBar(_ preview: ManualFocusPreview, limits: FocusSizing, actions: ManualFocusSheetActions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(preview.remainingMinutes) min left · \(limits.minimum)–\(limits.maximum) min allowed")
                if let note = preview.budget.note { Text(note) }
                ForEach(Array(preview.guidance.enumerated()), id: \.offset) { _, message in
                    Text(message)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            if let saveError = saveState.error {
                Text(saveError).font(.callout).foregroundStyle(.red)
            }
            if actions.usesBottomActionRow {
                let buttons = actionButtons(actions, prominentConfirm: true)
                HStack {
                    Spacer()
                    buttons.cancel
                    buttons.confirm
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial)
    }

    private func actionButtons(_ actions: ManualFocusSheetActions, prominentConfirm: Bool = false) -> FocusSheetActionPair {
        FocusSheetActionPair(actions: actions, prominentConfirm: prominentConfirm, onCancel: cancel, onConfirm: commit)
    }

    private func cancel() {
        saveState.cancel()
        if saveState.dismissed { dismiss() }
    }

    private func commit() {
        saveState.beginSave()
        Task {
            do {
                try await save(draft)
                saveState.endSave(error: nil)
            } catch {
                saveState.endSave(error: error.localizedDescription)
            }
            if saveState.dismissed { dismiss() }
        }
    }

    private func move(_ id: String, by offset: Int) {
        guard let index = draft.itemIDs.firstIndex(of: id), draft.itemIDs.indices.contains(index + offset) else { return }
        draft.itemIDs.swapAt(index, index + offset)
    }
}

/// The same Cancel and confirm controls, placed in the toolbar or the Mac bottom row.
private struct FocusSheetActionPair {
    let actions: ManualFocusSheetActions
    var prominentConfirm = false
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var cancel: FocusSheetButton {
        FocusSheetButton(button: actions.leading, shortcut: .cancelAction, action: onCancel)
    }

    var confirm: FocusSheetButton {
        FocusSheetButton(button: actions.trailing, shortcut: .defaultAction, prominent: prominentConfirm, action: onConfirm)
    }
}

private struct FocusSheetButton: View {
    let button: ManualFocusSheetActions.Button
    let shortcut: KeyboardShortcut
    var prominent = false
    let action: () -> Void

    var body: some View {
        // keyboardShortcut on the Group is the Scene method on Mac, so the chrome
        // is applied to the button through a ViewModifier.
        labeled
            .modifier(FocusSheetButtonChrome(shortcut: shortcut, prominent: prominent, enabled: button.isEnabled))
    }

    @ViewBuilder private var labeled: some View {
        if let symbol = button.symbolName {
            Button(action: action) { Image(systemName: symbol) }
                .accessibilityLabel(button.title)
        } else {
            Button(button.title, action: action)
        }
    }
}

/// Shortcut, style, and enabled state shared by the symbol and title forms of a sheet button.
private struct FocusSheetButtonChrome: ViewModifier {
    let shortcut: KeyboardShortcut
    let prominent: Bool
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if prominent {
            content.keyboardShortcut(shortcut).buttonStyle(.borderedProminent).disabled(!enabled)
        } else {
            content.keyboardShortcut(shortcut).disabled(!enabled)
        }
    }
}

private func manualFocusDevice() -> ManualFocusDevice {
    #if os(iOS)
    UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
    #else
    .mac
    #endif
}

private struct FocusConflictView: View {
    let session: FocusSession
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    var body: some View {
        let choices = session.snapshot?.choices ?? []
        NavigationStack {
            List {
                if let message { Text(message).foregroundStyle(.secondary) }
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, version in
                    Section(version.savedOnThisDevice ? "Version \(index + 1) · This device" : "Version \(index + 1)") {
                        Text(version.queue.topic).font(.headline)
                        Text("Started \(version.queue.pickedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(version.queue.entries, id: \.itemID) { Text($0.title) }
                        Button("Keep Version \(index + 1)") {
                            Task {
                                do {
                                    try await session.resolve(version, observed: Set(choices.map(\.id)))
                                    onSaved()
                                    dismiss()
                                } catch {
                                    message = error.localizedDescription
                                }
                            }
                        }
                    }
                }
                if choices.isEmpty { Text("Current Focus is up to date.") }
            }
            .navigationTitle("Resolve Focus Changes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .disabled(session.isSaving)
            .onChange(of: choices) { _, latest in
                if latest.isEmpty { dismiss() }
            }
        }
        .interactiveDismissDisabled(session.isSaving)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 440)
        #endif
    }
}
