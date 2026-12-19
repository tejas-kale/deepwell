import SwiftUI
import DeepwellModel
import DeepwellIndex

/// Standard text input sheet for adding or editing a note (on a highlighted passage or on the whole article).
/// Uses SwiftUI's native `TextEditor` so iPadOS Apple Scribble converts handwriting into editable text where available,
/// and keyboard typing/editing works across iPad, iPhone and Mac.
public struct AnnotationNoteEditor: View {
    let title: String
    let quote: String?
    @State private var noteText: String
    @State private var saveError: String?
    /// Returns an error message when saving fails (keeping the editor open to retry), or `nil` on success.
    let onSave: (String) -> String?
    let onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    public init(title: String, quote: String? = nil, initialNote: String = "",
                onSave: @escaping (String) -> String?, onDelete: (() -> Void)? = nil) {
        self.title = title
        self.quote = quote
        _noteText = State(initialValue: initialNote)
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var canSave: Bool {
        // Highlights can be saved with an empty note (note cleared); whole-article notes need text.
        quote != nil || !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if let quote, !quote.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Ayu.orange.opacity(0.8))
                            .frame(width: 3)
                        Text(quote)
                            .font(.callout.italic())
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $noteText)
                        .font(.body)
                        .frame(minHeight: 150)
                        .padding(6)
                        .background(Ayu.panel, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Ayu.chip))
                    if noteText.isEmpty {
                        Text("Write a note…")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }
                if let saveError {
                    Text(saveError)
                        .font(.caption)
                        .foregroundStyle(Ayu.red)
                }
                if let onDelete {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label(quote == nil ? "Remove Note" : "Remove Highlight", systemImage: "trash")
                    }
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(title)
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let error = onSave(noteText) {
                            saveError = error
                        } else {
                            saveError = nil
                            dismiss()
                        }
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }
}

/// Lists and edits annotations scoped strictly to the currently open article or book.
public struct ArticleAnnotationsSheet: View {
    let model: ArticleAnnotationsModel
    let chapters: [BookChapter]
    let onJump: (Annotation) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var addingArticleNote = false
    @State private var editing: Annotation?

    public init(model: ArticleAnnotationsModel, chapters: [BookChapter] = [], onJump: @escaping (Annotation) -> Void) {
        self.model = model
        self.chapters = chapters
        self.onJump = onJump
    }

    private var isBook: Bool { !chapters.isEmpty }
    private var wholeItemNoteLabel: String { isBook ? "Book Note" : "Article Note" }

    private struct ChapterGroup: Identifiable {
        let id: Int
        let title: String
        let annotations: [Annotation]
    }

    private var bookNotes: [Annotation] {
        model.annotations.filter { $0.anchor == nil }
    }

    private var chapterGroups: [ChapterGroup] {
        var grouped: [Int: [Annotation]] = [:]
        for ann in model.annotations {
            guard let anchor = ann.anchor else { continue }
            let chapter = anchor.chapter ?? 0
            grouped[chapter, default: []].append(ann)
        }
        return grouped.keys.sorted().map { chapter in
            let title = chapters.indices.contains(chapter) ? chapters[chapter].title : "Chapter \(chapter + 1)"
            return ChapterGroup(id: chapter, title: title, annotations: grouped[chapter] ?? [])
        }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if model.annotations.isEmpty {
                    ContentUnavailableView {
                        Label("No annotations yet", systemImage: "highlighter")
                    } description: {
                        Text(isBook
                             ? "Select a passage in the book and choose Highlight, or add a note for the whole book."
                             : "Select a passage in the article and choose Highlight, or add a note for the whole article.")
                    } actions: {
                        Button("Add \(wholeItemNoteLabel)") { addingArticleNote = true }
                    }
                } else if isBook {
                    List {
                        if !bookNotes.isEmpty {
                            Section("Book notes") {
                                ForEach(bookNotes) { ann in
                                    annotationRow(ann)
                                }
                            }
                        }
                        ForEach(chapterGroups) { group in
                            Section(group.title) {
                                ForEach(group.annotations) { ann in
                                    annotationRow(ann)
                                }
                            }
                        }
                    }
                } else {
                    List {
                        ForEach(model.annotations) { ann in
                            annotationRow(ann)
                        }
                    }
                }
            }
            .navigationTitle("Annotations")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { addingArticleNote = true } label: {
                        Label("Add \(wholeItemNoteLabel)", systemImage: "note.text.badge.plus")
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $addingArticleNote) {
                AnnotationNoteEditor(title: wholeItemNoteLabel) { text in
                    if model.addArticleNote(text) == nil {
                        return model.errorMessage ?? "Could not save note."
                    }
                    return nil
                }
            }
            .sheet(item: $editing) { ann in
                AnnotationNoteEditor(
                    title: ann.isArticleNote ? "Edit \(wholeItemNoteLabel)" : "Edit Highlight Note",
                    quote: ann.anchor?.quote,
                    initialNote: ann.note ?? "",
                    onSave: { text in
                        if model.updateNote(annotationID: ann.id, note: text) == nil {
                            return model.errorMessage ?? "Could not update note."
                        }
                        return nil
                    },
                    onDelete: {
                        model.delete(annotationID: ann.id)
                    }
                )
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 440)
        #endif
    }

    @ViewBuilder
    private func annotationRow(_ ann: Annotation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let anchor = ann.anchor {
                Button {
                    onJump(ann)
                    dismiss()
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Ayu.orange.opacity(0.8))
                            .frame(width: 3)
                        Text(anchor.quote)
                            .font(.callout)
                            .foregroundStyle(Ayu.text)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Label(isBook ? "Book note" : "Article note", systemImage: isBook ? "book.closed" : "doc.text")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if let note = ann.note, !note.isEmpty {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(ann.anchor == nil ? AnyShapeStyle(Ayu.text) : AnyShapeStyle(.secondary))
            }

            HStack(spacing: 12) {
                Text(ann.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Edit") { editing = ann }
                    .font(.caption)
                    .buttonStyle(.borderless)
                Button("Remove", role: .destructive) { model.delete(annotationID: ann.id) }
                    .font(.caption)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button("Remove", role: .destructive) { model.delete(annotationID: ann.id) }
            Button("Edit") { editing = ann }
        }
    }
}

/// Library-wide searchable list of all highlights and notes across saved articles and magazine articles.
public struct LibraryAnnotationsView: View {
    @Bindable var model: LibraryAnnotationsModel
    let onOpen: (IndexedAnnotation) -> Void

    public init(model: LibraryAnnotationsModel, onOpen: @escaping (IndexedAnnotation) -> Void) {
        self.model = model
        self.onOpen = onOpen
    }

    private var isSearching: Bool {
        !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func itemTypeSymbol(_ type: ItemType) -> String {
        switch type {
        case .magazineArticle: "newspaper"
        case .book: "book.closed"
        default: "doc.text"
        }
    }

    public var body: some View {
        List {
            ForEach(model.results) { entry in
                Button { onOpen(entry) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: itemTypeSymbol(entry.itemType))
                                .foregroundStyle(.secondary)
                            Text(entry.itemTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(entry.annotation.updatedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        if let anchor = entry.annotation.anchor {
                            HStack(alignment: .top, spacing: 8) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(Ayu.orange.opacity(0.8))
                                    .frame(width: 3)
                                Text(anchor.quote)
                                    .font(.callout)
                                    .foregroundStyle(Ayu.text)
                                    .lineLimit(3)
                            }
                        }
                        if let note = entry.annotation.note, !note.isEmpty {
                            Text(note)
                                .font(.subheadline)
                                .foregroundStyle(entry.annotation.anchor == nil ? AnyShapeStyle(Ayu.text) : AnyShapeStyle(.secondary))
                                .lineLimit(3)
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Open in Reader") { onOpen(entry) }
                    Button("Remove", role: .destructive) { model.delete(entry) }
                }
                .swipeActions(edge: .trailing) {
                    Button("Remove", role: .destructive) { model.delete(entry) }
                }
            }
        }
        .searchable(text: $model.searchText, prompt: "Search highlights and notes")
        .overlay {
            if model.results.isEmpty {
                ContentUnavailableView(
                    isSearching ? "No matching annotations" : "No annotations yet",
                    systemImage: isSearching ? "magnifyingglass" : "highlighter",
                    description: Text(isSearching ? "Try a different word from a highlight or note." : "Select a passage while reading an article to highlight it or add a note.")
                )
            }
        }
    }
}
