import Foundation

extension ItemType {
    /// Saved articles, extracted magazine articles and books support highlights and notes;
    /// transcripts, podcasts and original magazine files do not.
    public var supportsAnnotations: Bool {
        self == .article || self == .magazineArticle || self == .book
    }
}

/// Location of a highlighted passage inside an article's or book chapter's parsed `ArticleBlocks`.
/// Offsets are `Character` indices within the block's rendered `ArticleBlocks.attributed(_:)` text,
/// matching the indexing used by narration.
public struct AnnotationAnchor: Codable, Equatable, Hashable, Sendable {
    public var blockIndex: Int
    public var start: Int
    public var end: Int
    public var quote: String
    /// Zero-based chapter index for book annotations; nil for articles and legacy files.
    public var chapter: Int?

    public init(blockIndex: Int, start: Int, end: Int, quote: String, chapter: Int? = nil) {
        self.blockIndex = blockIndex
        self.start = start
        self.end = end
        self.quote = quote
        self.chapter = chapter
    }

    public var range: Range<Int>? {
        guard start >= 0, end > start else { return nil }
        return start..<end
    }
}

/// A highlight, passage note, or whole-article note attached to a library item.
/// Stable `id` and `deletedAt` tombstones let edits and deletions merge cleanly across devices.
public struct Annotation: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var itemID: String
    /// Nil for a whole-article note; non-nil for a passage highlight (with or without a note).
    public var anchor: AnnotationAnchor?
    public var note: String?
    public var createdAt: Date
    public var updatedAt: Date
    /// Non-nil when removed; kept as a tombstone so stale copies on other devices cannot restore it.
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString.lowercased(),
        itemID: String,
        anchor: AnnotationAnchor? = nil,
        note: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.itemID = itemID
        self.anchor = anchor
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var isHighlight: Bool { anchor != nil }
    public var isArticleNote: Bool { anchor == nil }
    public var hasNote: Bool { !(note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }

    /// Timestamp of the latest mutation on this record (edit or deletion).
    public var effectiveUpdatedAt: Date {
        if let deletedAt { return max(updatedAt, deletedAt) }
        return updatedAt
    }
}

/// All annotations (including tombstones) for a single library item.
public struct AnnotationDocument: Codable, Equatable, Sendable {
    public var version: Int
    public var itemID: String
    public var annotations: [Annotation]

    public init(version: Int = 1, itemID: String, annotations: [Annotation] = []) {
        self.version = version
        self.itemID = itemID
        self.annotations = annotations
    }

    /// Live annotations in reading order: whole-article notes first (newest first), then passage highlights
    /// ordered by block index, character offset, and creation time.
    public var activeAnnotations: [Annotation] {
        annotations.filter { !$0.isDeleted }.sorted { a, b in
            switch (a.anchor, b.anchor) {
            case (nil, nil):
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.id < b.id
            case (nil, .some):
                return true
            case (.some, nil):
                return false
            case (.some(let aa), .some(let ba)):
                if (aa.chapter ?? -1) != (ba.chapter ?? -1) { return (aa.chapter ?? -1) < (ba.chapter ?? -1) }
                if aa.blockIndex != ba.blockIndex { return aa.blockIndex < ba.blockIndex }
                if aa.start != ba.start { return aa.start < ba.start }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id < b.id
            }
        }
    }

    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
