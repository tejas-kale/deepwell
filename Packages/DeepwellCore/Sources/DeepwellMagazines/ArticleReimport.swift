import Foundation
import DeepwellLibrary
import DeepwellModel

public enum ArticleReimport {
    public enum Failure: LocalizedError {
        case missingIssue, invalidRange, ambiguousSection, empty, changed

        public var errorDescription: String? {
            switch self {
            case .missingIssue: "The original issue is unavailable. Check that it has downloaded."
            case .invalidRange: "The saved chapter range is missing or outside this issue."
            case .ambiguousSection: "The issue layout changed. Deepwell could not identify the saved article."
            case .empty: "The source returned no article text."
            case .changed: "The article changed during import. Try again."
            }
        }
    }

    public static func chapter(_ saved: ItemDocument, in library: URL) throws -> String {
        let item = saved.item
        guard let id = item.issueID, let url = IssueStore.url(for: id, in: library) else {
            throw Failure.missingIssue
        }
        let issue = try IssueExtractor.extract(url, imageFolder: IssueStore.imageLink(for: id))
        guard let range = IssuePosition.read(item), range.start >= 0, range.start <= range.end,
              range.end < issue.units.count else { throw Failure.invalidRange }
        let body: String
        if issue.hasUnlistedSections && !item.extraFrontmatter.contains(IssuePosition.sectionMarker) {
            // Older imports numbered only contents entries. An in-bounds index can now point at another article.
            func heading(_ text: String) -> String? {
                text.split(separator: "\n").first?.trimmingCharacters(in: .whitespaces)
            }
            guard let original = heading(saved.body), !original.isEmpty else { throw Failure.ambiguousSection }
            let matches = issue.units.filter { heading($0) == original }
            guard range.start == range.end, matches.count == 1, let match = matches.first else {
                throw Failure.ambiguousSection
            }
            body = match
        } else {
            body = issue.units[range.start...range.end].joined(separator: "\n\n")
        }
        guard MagazineService.wordCount(body) > 0 else { throw Failure.empty }
        try IssueStore.copyImages(of: issue, from: url, issueID: id, intoLibrary: library)
        return body
    }

    public static func replace(_ original: ItemDocument, at url: URL, with body: String) throws {
        let count = MagazineService.wordCount(body)
        guard count > 0 else { throw Failure.empty }
        try CoordinatedFile.update(url) { text in
            var current = try FrontmatterCodec.decode(text)
            guard current.item.id == original.item.id, current.body == original.body else { throw Failure.changed }
            current.body = body
            current.item.wordCount = count
            return FrontmatterCodec.encode(current)
        }
    }
}
