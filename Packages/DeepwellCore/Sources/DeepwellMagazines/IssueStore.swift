import Foundation
import CryptoKit
import DeepwellModel
import DeepwellLibrary

/// Originals live in `<library>/issues/<issueID>-<slug>.<pdf|epub>`. The issue id is the first 16 hex chars of the
/// file's SHA-256, so importing the same file twice stores it once.
public enum IssueStore {
    public static let folderName = "issues"

    public struct Ref: Equatable, Sendable {
        public var id: String
        public var url: URL
        public var isNew: Bool
    }

    public static func issuesFolder(in library: URL) -> URL { library.appendingPathComponent(folderName, isDirectory: true) }

    /// Copies `source` into `<library>/issues/` (no-op if the same bytes are already there). Fast; no model, no parsing.
    public static func stage(_ source: URL, intoLibrary library: URL, fileManager fm: FileManager = .default) throws -> Ref {
        guard let format = IssueFormat(pathExtension: source.pathExtension) else { throw MagazineError.unsupportedFile(source.lastPathComponent) }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        return try stage(data, fileName: source.lastPathComponent, format: format,
                         intoLibrary: library, fileManager: fm)
    }

    static func contentID(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func stage(_ data: Data, fileName: String, format: IssueFormat, intoLibrary library: URL,
                      fileManager fm: FileManager = .default) throws -> Ref {
        let id = contentID(data)
        if let existing = url(for: id, in: library, fileManager: fm) { return Ref(id: id, url: existing, isNew: false) }
        let folder = issuesFolder(in: library)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let slug = ItemFileWriter.slug((fileName as NSString).deletingPathExtension)
        let dest = folder.appendingPathComponent("\(id)-\(slug).\(format.rawValue)")
        let tmp = folder.appendingPathComponent(".\(id).tmp")
        try? fm.removeItem(at: tmp)
        try data.write(to: tmp)
        try fm.moveItem(at: tmp, to: dest)
        return Ref(id: id, url: dest, isNew: true)
    }

    /// An EPUB issue's images, copied out of the original at import: `<library>/issues/<issueID>/<zip path>`.
    /// Article Markdown links to them as `imageLink(for:)/<zip path>`, relative to the item file (item files live at
    /// the library root), which is how the readers and the Kindle packager resolve relative image links.
    public static func imagesFolder(for issueID: String, in library: URL) -> URL {
        issuesFolder(in: library).appendingPathComponent(issueID, isDirectory: true)
    }

    public static func imageLink(for issueID: String) -> String { "\(folderName)/\(issueID)" }

    /// A zip path as a Markdown link path: everything but unreserved characters and "/" percent-encoded, so spaces
    /// and parentheses cannot end the link early.
    static func encodePath(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")) ?? path
    }

    /// Copies `issue.images` out of the EPUB at `original` into `imagesFolder(for:in:)`. An image already there is
    /// left alone, so a second pass (or another device) does not rewrite it.
    static func copyImages(of issue: ExtractedIssue, from original: URL, issueID: String, intoLibrary library: URL,
                           fileManager fm: FileManager = .default) throws {
        guard !issue.images.isEmpty else { return }
        let zip = try ZipArchive(url: original)
        let folder = imagesFolder(for: issueID, in: library)
        for path in issue.images {
            let dest = folder.appendingPathComponent(path)
            guard !fm.fileExists(atPath: dest.path) else { continue }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try CoordinatedFile.write(zip.read(path), to: dest)
        }
    }

    public static func url(for issueID: String, in library: URL, fileManager fm: FileManager = .default) -> URL? {
        all(in: library, fileManager: fm).first { $0.id == issueID }?.url
    }

    public static func all(in library: URL, fileManager fm: FileManager = .default) -> [Ref] {
        let files = (try? fm.contentsOfDirectory(at: issuesFolder(in: library), includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { f in
            guard IssueFormat(pathExtension: f.pathExtension) != nil,
                  let r = f.lastPathComponent.range(of: "^[0-9a-f]{16}-", options: .regularExpression) else { return nil }
            return Ref(id: String(f.lastPathComponent[r].dropLast()), url: f, isNew: false)
        }.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }
}

/// Position of an article inside its issue, stored as `issue_start` / `issue_end` (0-based unit index: PDF page or
/// EPUB unit, `EPUBPackage.units`) in the article's frontmatter via `Item.extraFrontmatter`.
public enum IssuePosition {
    public static func read(_ item: Item) -> (start: Int, end: Int)? {
        func val(_ key: String) -> Int? {
            item.extraFrontmatter.first { $0.hasPrefix(key + ":") }
                .flatMap { Int($0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)) }
        }
        guard let s = val("issue_start") else { return nil }
        return (s, val("issue_end") ?? s)
    }

    static let sectionMarker = "issue_sections: article-headings"

    static func resolve(_ saved: ItemDocument, units: [String], legacyStarts: [Int]) throws -> ClosedRange<Int> {
        guard let range = read(saved.item), range.start >= 0, range.start <= range.end,
              range.end < units.count else { throw ArticleReimport.Failure.invalidRange }
        guard !legacyStarts.isEmpty, !saved.item.extraFrontmatter.contains(sectionMarker) else {
            return range.start...range.end
        }

        // Older versions also saved whole spine document numbers. Verify the first line before
        // using a translated position, since even an in-bounds number can select another article.
        func heading(_ text: String) -> String? {
            text.split(separator: "\n").first?.trimmingCharacters(in: .whitespaces)
        }
        guard let original = heading(saved.body), !original.isEmpty else { throw ArticleReimport.Failure.ambiguousSection }
        if legacyStarts.indices.contains(range.end), heading(units[legacyStarts[range.start]]) == original {
            return legacyStarts[range.start]...legacyStarts[range.end]
        }
        let matches = units.indices.filter { heading(units[$0]) == original }
        guard range.start == range.end, matches.count == 1, let match = matches.first else {
            throw ArticleReimport.Failure.ambiguousSection
        }
        return match...match
    }

    public static func write(start: Int, end: Int, to item: inout Item, hasUnlistedSections: Bool = false) {
        item.extraFrontmatter.removeAll { $0.hasPrefix("issue_start:") || $0.hasPrefix("issue_end:") || $0 == sectionMarker }
        if hasUnlistedSections { item.extraFrontmatter.append(sectionMarker) }
        item.extraFrontmatter.append("issue_start: \(start)")
        item.extraFrontmatter.append("issue_end: \(end)")
    }
}
