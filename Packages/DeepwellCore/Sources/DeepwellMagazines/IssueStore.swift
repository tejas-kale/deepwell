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

        let savedText = stripImageLines(saved.body)
        let savedHeading = firstLine(of: savedText)
        let savedTitle = normalizeLine(saved.item.title)
        let savedWords = tokens(of: savedText)
        let savedWordSet = Set(savedWords)
        let savedShingles = shingles(of: savedWords)

        let unitHeadings = units.map { firstLine(of: stripImageLines($0)) }
        let unitWords = units.map { tokens(of: stripImageLines($0)) }
        let unitWordSets = unitWords.map(Set.init)
        let unitShingles = unitWords.map(shingles(of:))

        let hasLegacyTranslation = !legacyStarts.isEmpty && !saved.item.extraFrontmatter.contains(sectionMarker)
        let legacyStartSet = Set(legacyStarts)
        let preferredRange: ClosedRange<Int>?
        if hasLegacyTranslation {
            preferredRange = legacyStarts.indices.contains(range.end)
                ? legacyStarts[range.start]...legacyStarts[range.end]
                : nil
        } else {
            preferredRange = range.start...range.end
        }

        struct ScoredCandidate {
            let range: ClosedRange<Int>
            let headingMatches: Bool
            let bodyScore: Double
            let combined: Double
        }

        var scored: [ScoredCandidate] = []
        var seen = Set<ClosedRange<Int>>()

        func record(_ candidate: ClosedRange<Int>, words: [String], wordSet: Set<String>, candidateShingles: Set<String>) {
            guard seen.insert(candidate).inserted else { return }
            let headingMatches = !savedHeading.isEmpty && unitHeadings[candidate.lowerBound] == savedHeading
            let bodyScore = computeBodyScore(
                savedWords: savedWordSet, savedShingles: savedShingles,
                candidateWords: wordSet, candidateShingles: candidateShingles
            )
            let combined = bodyScore > 0 ? bodyScore + (headingMatches ? 0.25 : 0.0) : 0.0
            scored.append(ScoredCandidate(range: candidate, headingMatches: headingMatches,
                                          bodyScore: bodyScore, combined: combined))
        }

        func evaluateRange(_ candidate: ClosedRange<Int>) {
            guard !seen.contains(candidate) else { return }
            var words: [String] = []
            for idx in candidate { words.append(contentsOf: unitWords[idx]) }
            record(candidate, words: words, wordSet: Set(words), candidateShingles: shingles(of: words))
        }

        if let preferredRange { evaluateRange(preferredRange) }

        let span = range.end - range.start + 1
        let maxShingles = max(savedShingles.count * 3, 60)

        for start in 0..<units.count {
            let headingHit = !savedHeading.isEmpty && unitHeadings[start] == savedHeading
            let contentHit: Bool
            if !savedShingles.isEmpty {
                contentHit = !unitShingles[start].isDisjoint(with: savedShingles)
            } else {
                contentHit = !savedWordSet.isEmpty && !unitWordSets[start].isDisjoint(with: savedWordSet)
            }
            guard headingHit || contentHit || start == preferredRange?.lowerBound else { continue }

            var runningWords: [String] = []
            var runningWordSet = Set<String>()
            var runningShingles = Set<String>()
            var consecutiveMisses = 0

            for end in start..<units.count {
                // Never expand a legacy article into an unlisted StartOfArticle section (such as crossword answers).
                if end > start && hasLegacyTranslation && !legacyStartSet.contains(end) { break }

                let unitHit: Bool
                if end == start {
                    unitHit = true
                } else if !savedShingles.isEmpty {
                    unitHit = !unitShingles[end].isDisjoint(with: savedShingles)
                } else {
                    unitHit = !savedWordSet.isEmpty && !unitWordSets[end].isDisjoint(with: savedWordSet)
                }
                if unitHit {
                    consecutiveMisses = 0
                } else {
                    consecutiveMisses += 1
                    if consecutiveMisses >= 2 && (end - start + 1) > span { break }
                }

                let prevCount = runningWords.count
                let nextWords = unitWords[end]
                runningWords.append(contentsOf: nextWords)
                runningWordSet.formUnion(unitWordSets[end])
                runningShingles.formUnion(unitShingles[end])
                // Add the up to two 3-word shingles that cross the boundary into this unit.
                if prevCount > 0 && !nextWords.isEmpty && runningWords.count >= 3 {
                    let firstStart = max(0, prevCount - 2)
                    let lastStart = min(prevCount - 1, runningWords.count - 3)
                    if firstStart <= lastStart {
                        for i in firstStart...lastStart {
                            runningShingles.insert("\(runningWords[i]) \(runningWords[i + 1]) \(runningWords[i + 2])")
                        }
                    }
                }

                record(start...end, words: runningWords, wordSet: runningWordSet, candidateShingles: runningShingles)
                if runningShingles.count > maxShingles && (end - start + 1) >= span { break }
            }
        }

        let bodyMatches = scored.filter { $0.bodyScore > 0 }
        let best = bodyMatches.max { a, b in
            if a.combined != b.combined { return a.combined < b.combined }
            if (a.range == preferredRange) != (b.range == preferredRange) { return b.range == preferredRange }
            return a.range.count > b.range.count
        }
        if let best, best.combined >= 0.35 {
            if best.range == preferredRange {
                return best.range
            }
            let bestDisjoint = bodyMatches
                .filter { !$0.range.overlaps(best.range) }
                .map(\.combined)
                .max() ?? 0.0
            if best.combined >= bestDisjoint + 0.10 {
                return best.range
            }
            throw ArticleReimport.Failure.ambiguousSection
        }

        let headingOnlyMatches = scored
            .filter { $0.headingMatches && ($0.range.count == span || $0.range == preferredRange) }
            .map(\.range)
        if let preferredRange, headingOnlyMatches.contains(preferredRange) {
            return preferredRange
        }
        if headingOnlyMatches.count == 1, let only = headingOnlyMatches.first {
            return only
        }
        if !hasLegacyTranslation, let preferredRange, !savedTitle.isEmpty,
           unitHeadings[preferredRange.lowerBound] == savedTitle {
            return preferredRange
        }
        throw ArticleReimport.Failure.ambiguousSection
    }

    private static func computeBodyScore(
        savedWords: Set<String>, savedShingles: Set<String>,
        candidateWords: Set<String>, candidateShingles: Set<String>
    ) -> Double {
        if savedShingles.count >= 3 && candidateShingles.count >= 3 {
            let overlap = savedShingles.intersection(candidateShingles).count
            let dice = 2.0 * Double(overlap) / Double(savedShingles.count + candidateShingles.count)
            return dice >= 0.35 ? dice : 0.0
        } else if !savedWords.isEmpty && !candidateWords.isEmpty {
            let overlap = savedWords.intersection(candidateWords).count
            let dice = 2.0 * Double(overlap) / Double(savedWords.count + candidateWords.count)
            return dice >= 0.60 ? dice : 0.0
        }
        return 0.0
    }

    private static func stripImageLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !(trimmed.hasPrefix("![") && trimmed.contains("](") && trimmed.hasSuffix(")"))
            }
            .joined(separator: "\n")
    }

    private static func firstLine(of text: String) -> String {
        for raw in text.split(separator: "\n") {
            let line = normalizeLine(String(raw))
            if !line.isEmpty { return line }
        }
        return ""
    }

    private static func normalizeLine(_ line: String) -> String {
        HTMLText.decodeNumericEntities(line)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func tokens(of text: String) -> [String] {
        HTMLText.decodeNumericEntities(text)
            .lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
    }

    private static func shingles(of words: [String]) -> Set<String> {
        guard words.count >= 3 else { return [] }
        var out = Set<String>()
        out.reserveCapacity(words.count - 2)
        for i in 0...(words.count - 3) {
            out.insert("\(words[i]) \(words[i + 1]) \(words[i + 2])")
        }
        return out
    }

    public static func write(start: Int, end: Int, to item: inout Item, hasUnlistedSections: Bool = false) {
        item.extraFrontmatter.removeAll { $0.hasPrefix("issue_start:") || $0.hasPrefix("issue_end:") || $0 == sectionMarker }
        if hasUnlistedSections { item.extraFrontmatter.append(sectionMarker) }
        item.extraFrontmatter.append("issue_start: \(start)")
        item.extraFrontmatter.append("issue_end: \(end)")
    }
}
