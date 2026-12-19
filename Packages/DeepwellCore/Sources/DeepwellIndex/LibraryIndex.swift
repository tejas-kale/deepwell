import Foundation
import DeepwellModel
import DeepwellTagging

/// One row of the index: an item plus where its file lives (relative to the library folder).
public struct IndexedItem: Equatable, Sendable {
    public var relativePath: String
    public var item: Item
    /// Search hit excerpt (only set for search results).
    public var snippet: String?
    /// Tags on this item that auto-tagging introduced and nobody has reviewed yet.
    public var newTags: [String] = []
    /// Cover file name inside a book's asset folder, if the book has a cover.
    public var coverFileName: String? = nil
}

public struct TagSummary: Equatable, Sendable {
    public var name: String
    public var itemCount: Int
    /// Items on which this tag is still flagged as new (unreviewed).
    public var newCount: Int
    public init(name: String, itemCount: Int, newCount: Int) {
        self.name = name; self.itemCount = itemCount; self.newCount = newCount
    }
}

public struct ItemFilter: Equatable, Sendable {
    public var type: ItemType?
    public var status: ItemStatus?
    /// Exact tag name; the item must carry it.
    public var tag: String?
    /// Only items that still have an unreviewed new-tag flag.
    public var hasNewTags: Bool
    public init(type: ItemType? = nil, status: ItemStatus? = nil, tag: String? = nil, hasNewTags: Bool = false) {
        self.type = type
        self.status = status
        self.tag = tag
        self.hasNewTags = hasNewTags
    }
}

/// One row of the annotation index: an active annotation plus its owning item's title, path and type.
public struct IndexedAnnotation: Equatable, Sendable, Identifiable {
    public var annotation: Annotation
    public var itemTitle: String
    public var itemPath: String
    public var itemType: ItemType
    public var snippet: String?

    public var id: String { annotation.id }

    public init(annotation: Annotation, itemTitle: String, itemPath: String, itemType: ItemType, snippet: String? = nil) {
        self.annotation = annotation
        self.itemTitle = itemTitle
        self.itemPath = itemPath
        self.itemType = itemType
        self.snippet = snippet
    }
}

/// SQLite index of the library (list + full-text search). Lives in Application Support, never in iCloud,
/// and holds nothing that cannot be rebuilt from the Markdown files (see `LibrarySync`).
public final class LibraryIndex: @unchecked Sendable {
    private let db: SQLiteDB
    private let lock = NSLock()
    private static let schemaVersion = 5
    private static let sep = "\u{1F}"

    public static func defaultIndexURL(fileManager fm: FileManager = .default) throws -> URL {
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = support.appendingPathComponent("Deepwell", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("index.sqlite")
    }

    public convenience init(url: URL) throws { try self.init(path: url.path) }

    /// In-memory index, for tests.
    public convenience init() throws { try self.init(path: ":memory:") }

    private init(path: String) throws {
        db = try SQLiteDB(path: path)
        try migrate()
    }

    private func migrate() throws {
        let version = try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        if version != Int64(Self.schemaVersion) {
            // The index is a cache: on any schema change just drop it and let the sync rebuild it.
            try db.exec("DROP TABLE IF EXISTS items")
            try db.exec("DROP TABLE IF EXISTS items_fts")
            try db.exec("DROP TABLE IF EXISTS annotations")
            try db.exec("DROP TABLE IF EXISTS annotations_fts")
            try db.exec("DROP TABLE IF EXISTS annotation_files")
            try db.exec("""
                CREATE TABLE items (
                  rowid INTEGER PRIMARY KEY AUTOINCREMENT,
                  path TEXT NOT NULL UNIQUE,
                  id TEXT NOT NULL, type TEXT NOT NULL, title TEXT NOT NULL,
                  source_url TEXT, author TEXT, captured_at REAL NOT NULL,
                  word_count INTEGER, duration_minutes INTEGER,
                  tags TEXT NOT NULL, new_tags TEXT NOT NULL DEFAULT '', status TEXT NOT NULL, progress REAL NOT NULL, issue_id TEXT, summary TEXT, cover TEXT,
                  mtime REAL NOT NULL
                )
                """)
            try db.exec("CREATE INDEX items_captured ON items(captured_at DESC)")
            try db.exec("CREATE VIRTUAL TABLE items_fts USING fts5(title, body, tokenize='unicode61 remove_diacritics 2')")
            try db.exec("""
                CREATE TABLE annotations (
                  rowid INTEGER PRIMARY KEY AUTOINCREMENT,
                  id TEXT NOT NULL UNIQUE,
                  item_id TEXT NOT NULL,
                  chapter INTEGER,
                  block_index INTEGER,
                  range_start INTEGER,
                  range_end INTEGER,
                  quote TEXT,
                  note TEXT,
                  created_at REAL NOT NULL,
                  updated_at REAL NOT NULL
                )
                """)
            try db.exec("CREATE INDEX annotations_item ON annotations(item_id)")
            try db.exec("CREATE INDEX annotations_updated ON annotations(updated_at DESC)")
            try db.exec("CREATE VIRTUAL TABLE annotations_fts USING fts5(quote, note, item_title, tokenize='unicode61 remove_diacritics 2')")
            try db.exec("""
                CREATE TABLE annotation_files (
                  item_id TEXT PRIMARY KEY,
                  mtime REAL NOT NULL
                )
                """)
            try db.exec("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    // MARK: Writes

    public func upsert(path: String, document: ItemDocument, modified: Date) throws {
        try locked {
            try db.transaction {
                try deleteLocked(path: path)
                let i = document.item
                try db.exec("""
                    INSERT INTO items (path,id,type,title,source_url,author,captured_at,word_count,duration_minutes,
                                       tags,new_tags,status,progress,issue_id,summary,cover,mtime)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, [
                        .text(path), .text(i.id), .text(i.type.rawValue), .text(i.title),
                        text(i.sourceURL?.absoluteString), text(i.author),
                        .double(i.capturedAt.timeIntervalSince1970),
                        int(i.wordCount), int(i.durationMinutes),
                        .text(i.tags.joined(separator: Self.sep)), .text(NewTagFlag.read(i).joined(separator: Self.sep)), .text(i.status.rawValue), .double(i.progress),
                        text(i.issueID), text(i.summary), text(i.bookDetails?.cover), .double(modified.timeIntervalSince1970),
                    ])
                let rowid = try db.query("SELECT last_insert_rowid()") { $0.int(0) }[0]
                try db.exec("INSERT INTO items_fts(rowid,title,body) VALUES (?,?,?)",
                            [.int(rowid), .text(i.title), .text(document.body)])
            }
        }
    }

    public func remove(path: String) throws {
        try locked { try db.transaction { try deleteLocked(path: path) } }
    }

    public func removeAll() throws {
        try locked {
            try db.exec("DELETE FROM items")
            try db.exec("DELETE FROM items_fts")
            try db.exec("DELETE FROM annotations")
            try db.exec("DELETE FROM annotations_fts")
            try db.exec("DELETE FROM annotation_files")
        }
    }

    // MARK: Annotations

    public func upsertAnnotations(itemID: String, document: AnnotationDocument, modified: Date) throws {
        try locked {
            try db.transaction {
                try deleteAnnotationsLocked(itemID: itemID)
                let title = try db.query("SELECT title FROM items WHERE id = ? LIMIT 1", [.text(itemID)]) { $0.text(0) ?? "" }.first ?? ""
                for ann in document.activeAnnotations {
                    try db.exec("""
                        INSERT INTO annotations (id, item_id, chapter, block_index, range_start, range_end, quote, note, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, [
                            .text(ann.id), .text(ann.itemID),
                            int(ann.anchor?.chapter),
                            int(ann.anchor?.blockIndex), int(ann.anchor?.start), int(ann.anchor?.end),
                            text(ann.anchor?.quote), text(ann.note),
                            .double(ann.createdAt.timeIntervalSince1970),
                            .double(ann.updatedAt.timeIntervalSince1970),
                        ])
                    let rowid = try db.query("SELECT last_insert_rowid()") { $0.int(0) }[0]
                    try db.exec("INSERT INTO annotations_fts(rowid, quote, note, item_title) VALUES (?, ?, ?, ?)",
                                [.int(rowid), .text(ann.anchor?.quote ?? ""), .text(ann.note ?? ""), .text(title)])
                }
                try db.exec("INSERT OR REPLACE INTO annotation_files (item_id, mtime) VALUES (?, ?)",
                            [.text(itemID), .double(modified.timeIntervalSince1970)])
            }
        }
    }

    public func removeAnnotations(itemID: String) throws {
        try locked {
            try db.transaction {
                try deleteAnnotationsLocked(itemID: itemID)
                try db.exec("DELETE FROM annotation_files WHERE item_id = ?", [.text(itemID)])
            }
        }
    }

    public func indexedAnnotationModificationDates() throws -> [String: Date] {
        try locked {
            let rows = try db.query("SELECT item_id, mtime FROM annotation_files") { ($0.text(0) ?? "", $0.double(1)) }
            return Dictionary(rows.map { ($0.0, Date(timeIntervalSince1970: $0.1)) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// Active annotations for one article or book, ordered cleanly (whole-item notes first, then by chapter, block and offset).
    public func annotations(forItemID itemID: String) throws -> [Annotation] {
        try locked {
            let rows = try db.query("""
                SELECT id, item_id, chapter, block_index, range_start, range_end, quote, note, created_at, updated_at
                FROM annotations
                WHERE item_id = ?
                """, [.text(itemID)]) { Self.decodeAnnotation($0) }
            return AnnotationDocument(itemID: itemID, annotations: rows).activeAnnotations
        }
    }

    /// Active annotations across the library, newest first. Only annotations whose owning item exists are returned.
    public func listAnnotations(limit: Int = 500) throws -> [IndexedAnnotation] {
        try locked {
            try db.query("""
                SELECT a.id, a.item_id, a.chapter, a.block_index, a.range_start, a.range_end, a.quote, a.note, a.created_at, a.updated_at,
                       i.title, i.path, i.type
                FROM annotations a
                JOIN items i ON i.id = a.item_id
                ORDER BY a.updated_at DESC, a.id
                LIMIT ?
                """, [.int(Int64(limit))]) { Self.decodeIndexedAnnotation($0, snippet: nil) }
        }
    }

    /// Full-text search over highlighted passages, notes, and their owning item titles.
    public func searchAnnotations(_ text: String, limit: Int = 200) throws -> [IndexedAnnotation] {
        guard let match = Self.matchExpression(text) else { return try listAnnotations(limit: limit) }
        return try locked {
            try db.query("""
                SELECT a.id, a.item_id, a.chapter, a.block_index, a.range_start, a.range_end, a.quote, a.note, a.created_at, a.updated_at,
                       i.title, i.path, i.type,
                       snippet(annotations_fts, 1, '[', ']', '…', 12)
                FROM annotations_fts
                JOIN annotations a ON a.rowid = annotations_fts.rowid
                JOIN items i ON i.id = a.item_id
                WHERE annotations_fts MATCH ?
                ORDER BY bm25(annotations_fts, 2.0, 3.0, 1.0), a.updated_at DESC
                LIMIT ?
                """, [.text(match), .int(Int64(limit))]) { Self.decodeIndexedAnnotation($0, snippet: $0.text(13)) }
        }
    }

    public var annotationCount: Int {
        (try? locked {
            try db.query("SELECT count(*) FROM annotations a JOIN items i ON i.id = a.item_id") { Int($0.int(0)) }.first ?? 0
        }) ?? 0
    }

    private func deleteAnnotationsLocked(itemID: String) throws {
        let rowids = try db.query("SELECT rowid FROM annotations WHERE item_id = ?", [.text(itemID)]) { $0.int(0) }
        for r in rowids {
            try db.exec("DELETE FROM annotations_fts WHERE rowid = ?", [.int(r)])
            try db.exec("DELETE FROM annotations WHERE rowid = ?", [.int(r)])
        }
    }

    private func deleteLocked(path: String) throws {
        let rowids = try db.query("SELECT rowid FROM items WHERE path = ?", [.text(path)]) { $0.int(0) }
        for r in rowids {
            try db.exec("DELETE FROM items_fts WHERE rowid = ?", [.int(r)])
            try db.exec("DELETE FROM items WHERE rowid = ?", [.int(r)])
        }
    }

    // MARK: Reads

    /// path -> modification time recorded at last index; used to skip unchanged files.
    public func indexedModificationDates() throws -> [String: Date] {
        try locked {
            let rows = try db.query("SELECT path, mtime FROM items") { ($0.text(0) ?? "", $0.double(1)) }
            return Dictionary(rows.map { ($0.0, Date(timeIntervalSince1970: $0.1)) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// WHERE fragments for a filter; `p` is the column prefix ("i." in the search join).
    private static func conditions(_ f: ItemFilter, prefix p: String) -> ([String], [SQLiteDB.Value]) {
        var c: [String] = [], v: [SQLiteDB.Value] = []
        if let t = f.type { c.append("\(p)type = ?"); v.append(.text(t.rawValue)) }
        if let s = f.status { c.append("\(p)status = ?"); v.append(.text(s.rawValue)) }
        if let tag = f.tag {
            c.append("instr(char(31) || \(p)tags || char(31), char(31) || ? || char(31)) > 0")
            v.append(.text(tag))
        }
        if f.hasNewTags { c.append("\(p)new_tags <> ''") }
        return (c, v)
    }

    /// Every tag in the library with how many items carry it and how many of those still have it flagged new.
    public func tagSummaries() throws -> [TagSummary] {
        try locked {
            let rows = try db.query("SELECT tags, new_tags FROM items") { ($0.text(0) ?? "", $0.text(1) ?? "") }
            var counts: [String: (Int, Int)] = [:]
            for (tags, new) in rows {
                let flagged = Set(new.isEmpty ? [] : new.components(separatedBy: Self.sep))
                for t in Set(tags.isEmpty ? [] : tags.components(separatedBy: Self.sep)) {
                    var c = counts[t] ?? (0, 0)
                    c.0 += 1
                    if flagged.contains(t) { c.1 += 1 }
                    counts[t] = c
                }
            }
            return counts.map { TagSummary(name: $0.key, itemCount: $0.value.0, newCount: $0.value.1) }
                .sorted { $0.itemCount != $1.itemCount ? $0.itemCount > $1.itemCount : $0.name < $1.name }
        }
    }

    public func list(filter: ItemFilter = ItemFilter()) throws -> [IndexedItem] {
        try locked {
            let (conds, params) = Self.conditions(filter, prefix: "")
            let clause = conds.isEmpty ? "" : "WHERE " + conds.joined(separator: " AND ")
            return try db.query("SELECT \(Self.columns) FROM items \(clause) ORDER BY captured_at DESC, path", params) {
                Self.decode($0, snippet: nil)
            }
        }
    }

    public func item(atPath path: String) throws -> IndexedItem? {
        try locked {
            try db.query("SELECT \(Self.columns) FROM items WHERE path = ?", [.text(path)]) { Self.decode($0, snippet: nil) }.first
        }
    }

    public var count: Int {
        (try? locked { try db.query("SELECT count(*) FROM items") { Int($0.int(0)) }.first ?? 0 }) ?? 0
    }

    /// Full-text search over title and body. Every word must match; the last word matches as a prefix.
    public func search(_ text: String, filter: ItemFilter = ItemFilter(), limit: Int = 200) throws -> [IndexedItem] {
        guard let match = Self.matchExpression(text) else { return try list(filter: filter) }
        return try locked {
            let (conds, fparams) = Self.conditions(filter, prefix: "i.")
            let extra = conds.map { " AND " + $0 }.joined()
            var params: [SQLiteDB.Value] = [.text(match)] + fparams
            params.append(.int(Int64(limit)))
            let cols = Self.columns.split(separator: ",").map { "i." + $0 }.joined(separator: ", ")
            return try db.query("""
                SELECT \(cols), snippet(items_fts, 1, '[', ']', '…', 12)
                FROM items_fts JOIN items i ON i.rowid = items_fts.rowid
                WHERE items_fts MATCH ?\(extra)
                ORDER BY bm25(items_fts, 5.0, 1.0)
                LIMIT ?
                """, params) { Self.decode($0, snippet: $0.text(16)) }
        }
    }

    /// "foo bar" -> `"foo" "bar"*`. Returns nil if there are no searchable words.
    static func matchExpression(_ input: String) -> String? {
        let words = input.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return nil }
        return words.enumerated().map { i, w in
            "\"\(w)\"" + (i == words.count - 1 ? "*" : "")
        }.joined(separator: " ")
    }

    // MARK: Helpers

    private static let columns = "path,id,type,title,source_url,author,captured_at,word_count,duration_minutes,tags,status,progress,issue_id,new_tags,summary,cover"

    private static func decode(_ r: SQLiteDB.Row, snippet: String?) -> IndexedItem {
        let tags = r.text(9) ?? ""
        var item = Item(
            id: r.text(1) ?? "", type: ItemType(rawValue: r.text(2) ?? "") ?? .article, title: r.text(3) ?? "",
            sourceURL: r.text(4).flatMap(URL.init(string:)), author: r.text(5),
            capturedAt: Date(timeIntervalSince1970: r.double(6)),
            wordCount: r.isNull(7) ? nil : Int(r.int(7)), durationMinutes: r.isNull(8) ? nil : Int(r.int(8)),
            tags: tags.isEmpty ? [] : tags.components(separatedBy: sep),
            status: ItemStatus(rawValue: r.text(10) ?? "") ?? .unread, progress: r.double(11), issueID: r.text(12))
        item.summary = r.text(14)
        let new = r.text(13) ?? ""
        return IndexedItem(relativePath: r.text(0) ?? "", item: item, snippet: snippet,
                           newTags: new.isEmpty ? [] : new.components(separatedBy: sep),
                           coverFileName: r.text(15))
    }

    private static func decodeAnnotation(_ r: SQLiteDB.Row) -> Annotation {
        let anchor: AnnotationAnchor?
        if !r.isNull(3), !r.isNull(4), !r.isNull(5) {
            let chapter = r.isNull(2) ? nil : Int(r.int(2))
            anchor = AnnotationAnchor(blockIndex: Int(r.int(3)), start: Int(r.int(4)), end: Int(r.int(5)), quote: r.text(6) ?? "", chapter: chapter)
        } else {
            anchor = nil
        }
        return Annotation(
            id: r.text(0) ?? "",
            itemID: r.text(1) ?? "",
            anchor: anchor,
            note: r.text(7),
            createdAt: Date(timeIntervalSince1970: r.double(8)),
            updatedAt: Date(timeIntervalSince1970: r.double(9))
        )
    }

    private static func decodeIndexedAnnotation(_ r: SQLiteDB.Row, snippet: String?) -> IndexedAnnotation {
        let ann = decodeAnnotation(r)
        return IndexedAnnotation(
            annotation: ann,
            itemTitle: r.text(10) ?? "",
            itemPath: r.text(11) ?? "",
            itemType: ItemType(rawValue: r.text(12) ?? "") ?? .article,
            snippet: snippet
        )
    }

    private func text(_ s: String?) -> SQLiteDB.Value { s.map { .text($0) } ?? .null }
    private func int(_ i: Int?) -> SQLiteDB.Value { i.map { .int(Int64($0)) } ?? .null }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }
}
