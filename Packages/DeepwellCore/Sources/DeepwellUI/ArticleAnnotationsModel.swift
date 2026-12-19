import Foundation
import Observation
import DeepwellModel
import DeepwellLibrary
import DeepwellIndex

/// Shared sidecar reload + SQLite index refresh used after any annotation mutation.
enum AnnotationIndexSync {
    @discardableResult
    static func refresh(itemID: String, library: URL, index: LibraryIndex?) throws -> AnnotationDocument {
        let store = AnnotationStore(library: library)
        let doc = try store.load(itemID: itemID)
        let url = AnnotationStore.url(forItemID: itemID, inLibrary: library)
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
        try index?.upsertAnnotations(itemID: itemID, document: doc, modified: mtime)
        return doc
    }
}

/// Manages highlights and notes for a single open article or extracted magazine article.
@Observable
@MainActor
public final class ArticleAnnotationsModel {
    public let itemID: String
    public let library: URL
    private let index: LibraryIndex?

    public private(set) var annotations: [Annotation] = []
    public var focusedAnnotationID: String?
    public var scrollTarget: AnnotationScrollTarget?
    public var errorMessage: String?

    public init(itemID: String, library: URL, index: LibraryIndex? = nil) {
        self.itemID = itemID
        self.library = library
        self.index = index
        reload()
    }

    public var overlay: AnnotationOverlay {
        AnnotationOverlay(annotations: annotations, focusedAnnotationID: focusedAnnotationID)
    }

    public func overlay(forChapter chapter: Int) -> AnnotationOverlay {
        AnnotationOverlay(annotations: annotations, focusedAnnotationID: focusedAnnotationID, chapter: chapter)
    }

    public func reload() {
        do {
            let doc = try AnnotationStore(library: library).load(itemID: itemID)
            annotations = doc.activeAnnotations
            errorMessage = nil
        } catch {
            errorMessage = "Could not load annotations: \(error.localizedDescription)"
        }
    }

    @discardableResult
    public func addHighlight(anchor: AnnotationAnchor, note: String? = nil) -> Annotation? {
        do {
            let store = AnnotationStore(library: library)
            let created = try store.addHighlight(itemID: itemID, anchor: anchor, note: note)
            syncAndReload(store: store)
            focusedAnnotationID = created.id
            return created
        } catch {
            errorMessage = "Could not save highlight: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    public func addArticleNote(_ text: String) -> Annotation? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let store = AnnotationStore(library: library)
            let created = try store.addArticleNote(itemID: itemID, note: trimmed)
            syncAndReload(store: store)
            focusedAnnotationID = created.id
            return created
        } catch {
            errorMessage = "Could not save note: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    public func updateNote(annotationID: String, note: String?) -> Annotation? {
        do {
            let store = AnnotationStore(library: library)
            let updated = try store.updateNote(itemID: itemID, annotationID: annotationID, note: note)
            syncAndReload(store: store)
            return updated
        } catch {
            errorMessage = "Could not update note: \(error.localizedDescription)"
            return nil
        }
    }

    public func delete(annotationID: String) {
        do {
            let store = AnnotationStore(library: library)
            _ = try store.delete(itemID: itemID, annotationID: annotationID)
            if focusedAnnotationID == annotationID { focusedAnnotationID = nil }
            syncAndReload(store: store)
        } catch {
            errorMessage = "Could not remove annotation: \(error.localizedDescription)"
        }
    }

    public func jumpTo(_ annotation: Annotation) {
        guard let anchor = annotation.anchor else { return }
        focusedAnnotationID = annotation.id
        scrollTarget = AnnotationScrollTarget(blockIndex: anchor.blockIndex, annotationID: annotation.id, chapter: anchor.chapter)
    }

    public func jumpTo(blockIndex: Int, annotationID: String? = nil, chapter: Int? = nil) {
        if let annotationID { focusedAnnotationID = annotationID }
        scrollTarget = AnnotationScrollTarget(blockIndex: blockIndex, annotationID: annotationID, chapter: chapter)
    }

    public func consumeScrollTarget(_ id: UUID) {
        if scrollTarget?.id == id {
            scrollTarget = nil
        }
    }

    private func syncAndReload(store: AnnotationStore) {
        do {
            let doc = try AnnotationIndexSync.refresh(itemID: itemID, library: library, index: index)
            annotations = doc.activeAnnotations
            errorMessage = nil
        } catch {
            errorMessage = "Could not refresh annotations: \(error.localizedDescription)"
        }
    }
}

/// Manages browsing and searching highlights and notes across the entire library.
@Observable
@MainActor
public final class LibraryAnnotationsModel {
    private let index: LibraryIndex
    public let library: URL

    public var searchText = "" {
        didSet { if searchText != oldValue { reload() } }
    }
    public private(set) var results: [IndexedAnnotation] = []
    public var errorMessage: String?

    public init(index: LibraryIndex, library: URL) {
        self.index = index
        self.library = library
        reload()
    }

    public func reload() {
        do {
            results = try index.searchAnnotations(searchText)
            errorMessage = nil
        } catch {
            errorMessage = "Could not search annotations: \(error.localizedDescription)"
        }
    }

    public func delete(_ entry: IndexedAnnotation) {
        do {
            let store = AnnotationStore(library: library)
            _ = try store.delete(itemID: entry.annotation.itemID, annotationID: entry.annotation.id)
            try AnnotationIndexSync.refresh(itemID: entry.annotation.itemID, library: library, index: index)
            reload()
        } catch {
            errorMessage = "Could not remove annotation: \(error.localizedDescription)"
        }
    }
}
