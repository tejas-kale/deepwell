import DeepwellMenu
import DeepwellModel
import SwiftUI

struct ManualFocusActions: View {
    let session: FocusSession
    let items: () -> [Item]
    let sizing: () -> FocusSizing
    var onSaved: () -> Void = {}
    @State private var draft: ManualFocusDraft?
    @State private var reviewing = false

    var body: some View {
        if let snapshot = session.snapshot {
            VStack(spacing: 4) {
                if snapshot.hasUnavailableVersions {
                    Text("Some Current Focus versions are unavailable.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    if snapshot.choices.isEmpty {
                        if snapshot.queue?.manualID != nil {
                            Button("Edit Focus") { draft = snapshot.manualDraft(editing: true) }
                        }
                        Button("New Manual Focus") { draft = snapshot.manualDraft(editing: false) }
                    } else {
                        Button("Resolve Focus Changes", systemImage: "exclamationmark.circle") { reviewing = true }
                    }
                }
            }
            .disabled(session.isSaving)
            .sheet(item: $draft) { draft in
                ManualFocusEditor(draft: draft, items: items, sizing: sizing) { draft in
                    try await session.save(draft, sizing: sizing())
                    onSaved()
                }
            }
            .sheet(isPresented: $reviewing) {
                FocusConflictView(session: session, onSaved: onSaved)
            }
        }
    }
}

private struct ManualFocusEditor: View {
    @State var draft: ManualFocusDraft
    let items: () -> [Item]
    let sizing: () -> FocusSizing
    let save: (ManualFocusDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var saving = false
    @State private var saveError: String?

    var body: some View {
        let limits = sizing()
        let preview = ManualFocusPreview.evaluate(draft, items: items(), sizing: limits)
        NavigationStack {
            List {
                Section("Title") {
                    TextField("Focus title", text: $draft.title)
                }
                Section("Reading order") {
                    ForEach(preview.rows) { row in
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
                    Button("Add Captures", systemImage: "plus") { picking = true }
                }
                Section("Weekly time") {
                    Text("\(preview.remainingMinutes) min left · \(limits.minimum)–\(limits.maximum) min allowed")
                    ForEach(preview.problems, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                    if let saveError { Text(saveError).foregroundStyle(.red) }
                }
            }
            .navigationTitle(draft.isEditing ? "Edit Current Focus" : "New Manual Focus")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        saveError = nil
                        Task {
                            defer { saving = false }
                            do {
                                try await save(draft)
                                dismiss()
                            } catch {
                                saveError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!preview.problems.isEmpty || saving)
                }
            }
            .disabled(saving)
            .sheet(isPresented: $picking) {
                FocusCapturePicker(candidates: preview.candidates.filter { !draft.itemIDs.contains($0.id) }) {
                    draft.itemIDs.append(contentsOf: $0)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 470)
        #endif
    }

    private func move(_ id: String, by offset: Int) {
        guard let index = draft.itemIDs.firstIndex(of: id), draft.itemIDs.indices.contains(index + offset) else { return }
        draft.itemIDs.swapAt(index, index + offset)
    }
}

private struct FocusCapturePicker: View {
    let candidates: [MenuCandidate]
    let add: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selected: [String] = []

    var body: some View {
        let filtered = candidates.filter { candidate in
            search.isEmpty || candidate.title.localizedStandardContains(search)
                || candidate.tags.contains { $0.localizedStandardContains(search) }
        }
        NavigationStack {
            List(filtered, id: \.id) { capture in
                let checked = selected.contains(capture.id)
                Button {
                    if checked { selected.removeAll { $0 == capture.id } }
                    else { selected.append(capture.id) }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(capture.title)
                            Text("\(capture.minutes) min left").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
            .overlay {
                if filtered.isEmpty { ContentUnavailableView("No eligible captures", systemImage: "magnifyingglass") }
            }
            .navigationTitle("Add Captures")
            .searchable(text: $search, prompt: "Search titles and tags")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "Add" : "Add (\(selected.count))") {
                        add(selected)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 410, minHeight: 400)
        #endif
    }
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
