import Foundation
import DeepwellModel

/// Pure, deterministic merge for concurrent annotation edits across devices.
///
/// Rules per annotation `id`:
/// - Union of all annotation IDs across `current` and `others`.
/// - The record with the later `effectiveUpdatedAt` (`max(updatedAt, deletedAt)`) wins.
/// - On an exact timestamp tie, a tombstone (`deletedAt != nil`) beats a live record so a deletion is not lost;
///   if both are live or both deleted, `current` (or the earlier version in order) wins.
/// - Independent edits to different annotations always survive, and stale copies cannot resurrect deleted ones.
public enum AnnotationMerge {
    public static func merge(current: AnnotationDocument, others: [AnnotationDocument]) -> AnnotationDocument {
        var byID: [String: Annotation] = [:]
        var order: [String] = []

        func ingest(_ doc: AnnotationDocument) {
            for annotation in doc.annotations {
                guard let existing = byID[annotation.id] else {
                    byID[annotation.id] = annotation
                    order.append(annotation.id)
                    continue
                }
                if shouldReplace(existing: existing, candidate: annotation) {
                    byID[annotation.id] = annotation
                }
            }
        }

        ingest(current)
        for other in others { ingest(other) }

        let merged = order.compactMap { byID[$0] }.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id < b.id
        }
        return AnnotationDocument(version: max(current.version, others.map(\.version).max() ?? current.version),
                                  itemID: current.itemID,
                                  annotations: merged)
    }

    private static func shouldReplace(existing: Annotation, candidate: Annotation) -> Bool {
        // Tombstone dominance: once an annotation id is deleted, a stale copy from another device
        // cannot resurrect it even if an offline edit carries a later timestamp.
        if existing.isDeleted != candidate.isDeleted {
            return candidate.isDeleted
        }
        let existingTime = existing.effectiveUpdatedAt
        let candidateTime = candidate.effectiveUpdatedAt
        if candidateTime != existingTime {
            return candidateTime > existingTime
        }
        return false
    }
}

public enum AnnotationStoreError: Error, LocalizedError, Equatable {
    case evictedInICloud

    public var errorDescription: String? {
        switch self {
        case .evictedInICloud:
            "Annotations for this article have not finished downloading from iCloud yet. Try again in a moment."
        }
    }
}

/// Coordinated per-item storage for highlights and notes under `<library>/.deepwell/annotations/<itemID>.json`.
///
/// Keeping annotations in `.deepwell/annotations/` keeps existing `.md` item files untouched and readable without
/// annotation data, avoids write conflicts with reading progress and tagging, and keeps annotation records out of
/// every AI provider pipeline.
public struct AnnotationStore: Sendable {
    public let library: URL

    public init(library: URL) {
        self.library = library
    }

    public static func directory(inLibrary library: URL) -> URL {
        library
            .appendingPathComponent(".deepwell", isDirectory: true)
            .appendingPathComponent("annotations", isDirectory: true)
    }

    public static func url(forItemID itemID: String, inLibrary library: URL) -> URL {
        let safe = sanitizedID(itemID)
        return directory(inLibrary: library).appendingPathComponent("\(safe).json")
    }

    /// True for a visible `.json` file directly inside `<library>/.deepwell/annotations/`.
    public static func isAnnotationFile(_ url: URL) -> Bool {
        guard !url.lastPathComponent.hasPrefix("."),
              url.pathExtension.lowercased() == "json" else { return false }
        let parent = url.deletingLastPathComponent()
        let grandParent = parent.deletingLastPathComponent()
        return parent.lastPathComponent == "annotations" && grandParent.lastPathComponent == ".deepwell"
    }

    /// Reads the item's annotation document under file coordination. Returns an empty document only when
    /// neither the sidecar file nor an evicted `.icloud` placeholder exists.
    public func load(itemID: String, fileManager fm: FileManager = .default) throws -> AnnotationDocument {
        let fileURL = Self.url(forItemID: itemID, inLibrary: library)
        let placeholder = Self.placeholderURL(forReal: fileURL)
        if !fm.fileExists(atPath: fileURL.path) {
            if fm.fileExists(atPath: placeholder.path) {
                throw AnnotationStoreError.evictedInICloud
            }
            return AnnotationDocument(itemID: itemID)
        }
        let data = try CoordinatedFile.read(fileURL)
        return try AnnotationDocument.decoder.decode(AnnotationDocument.self, from: data)
    }

    /// Coordinated read-modify-write for an item's annotations.
    /// Never overwrites an existing unreadable or evicted sidecar with an empty document.
    @discardableResult
    public func update(itemID: String, fileManager fm: FileManager = .default,
                       _ transform: (inout AnnotationDocument) -> Void) throws -> AnnotationDocument {
        let dir = Self.directory(inLibrary: library)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = Self.url(forItemID: itemID, inLibrary: library)
        let placeholder = Self.placeholderURL(forReal: fileURL)

        var result = AnnotationDocument(itemID: itemID)
        try CoordinatedFile.coordinateWriting(fileURL) { coordinatedURL in
            var doc: AnnotationDocument
            if fm.fileExists(atPath: coordinatedURL.path) {
                let data = try Data(contentsOf: coordinatedURL)
                doc = try AnnotationDocument.decoder.decode(AnnotationDocument.self, from: data)
            } else if fm.fileExists(atPath: placeholder.path) {
                throw AnnotationStoreError.evictedInICloud
            } else {
                doc = AnnotationDocument(itemID: itemID)
            }
            transform(&doc)
            let encoded = try AnnotationDocument.encoder.encode(doc)
            try encoded.write(to: coordinatedURL, options: .atomic)
            result = doc
        }
        return result
    }

    public static func placeholderURL(forReal url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    @discardableResult
    public func addHighlight(itemID: String, anchor: AnnotationAnchor, note: String? = nil,
                             id: String = UUID().uuidString.lowercased(), now: Date = Date()) throws -> Annotation {
        let cleaned = cleanNote(note)
        let annotation = Annotation(id: id, itemID: itemID, anchor: anchor, note: cleaned, createdAt: now, updatedAt: now)
        try update(itemID: itemID) { doc in
            doc.annotations.removeAll { $0.id == id }
            doc.annotations.append(annotation)
        }
        return annotation
    }

    @discardableResult
    public func addArticleNote(itemID: String, note: String,
                               id: String = UUID().uuidString.lowercased(), now: Date = Date()) throws -> Annotation {
        let cleaned = cleanNote(note) ?? ""
        let annotation = Annotation(id: id, itemID: itemID, anchor: nil, note: cleaned, createdAt: now, updatedAt: now)
        try update(itemID: itemID) { doc in
            doc.annotations.removeAll { $0.id == id }
            doc.annotations.append(annotation)
        }
        return annotation
    }

    @discardableResult
    public func updateNote(itemID: String, annotationID: String, note: String?, now: Date = Date()) throws -> Annotation? {
        let cleaned = cleanNote(note)
        var updated: Annotation?
        try update(itemID: itemID) { doc in
            guard let idx = doc.annotations.firstIndex(where: { $0.id == annotationID && !$0.isDeleted }) else { return }
            doc.annotations[idx].note = cleaned
            doc.annotations[idx].updatedAt = max(now, doc.annotations[idx].updatedAt)
            updated = doc.annotations[idx]
        }
        return updated
    }

    @discardableResult
    public func delete(itemID: String, annotationID: String, now: Date = Date()) throws -> Bool {
        var didDelete = false
        try update(itemID: itemID) { doc in
            guard let idx = doc.annotations.firstIndex(where: { $0.id == annotationID && !$0.isDeleted }) else { return }
            let stamp = max(now, doc.annotations[idx].updatedAt)
            doc.annotations[idx].deletedAt = stamp
            doc.annotations[idx].updatedAt = stamp
            didDelete = true
        }
        return didDelete
    }

    /// Removes the annotation sidecar file for an item that is being deleted from the library.
    public func removeFile(itemID: String, fileManager fm: FileManager = .default) {
        let fileURL = Self.url(forItemID: itemID, inLibrary: library)
        guard fm.fileExists(atPath: fileURL.path) else { return }
        try? CoordinatedFile.delete(fileURL, fileManager: fm)
    }

    private func cleanNote(_ note: String?) -> String? {
        guard let note else { return nil }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sanitizedID(_ itemID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = itemID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let out = String(cleaned)
        return out.isEmpty ? "unknown" : out
    }
}
