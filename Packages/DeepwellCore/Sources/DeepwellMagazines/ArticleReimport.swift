import Foundation
import DeepwellLibrary
import DeepwellModel

public enum ArticleReimport {
    public enum Failure: LocalizedError {
        case missingIssue, invalidRange, empty, changed

        public var errorDescription: String? {
            switch self {
            case .missingIssue: "The original issue is unavailable. Check that it has downloaded."
            case .invalidRange: "The saved chapter range is missing or outside this issue."
            case .empty: "The source returned no article text."
            case .changed: "The article changed during import. Try again."
            }
        }
    }

    public static func chapter(_ item: Item, in library: URL) throws -> String {
        guard let id = item.issueID, let url = IssueStore.url(for: id, in: library) else {
            throw Failure.missingIssue
        }
        let issue = try IssueExtractor.extract(url, imageFolder: IssueStore.imageLink(for: id))
        guard let range = IssuePosition.read(item), range.start >= 0, range.start <= range.end,
              range.end < issue.units.count else { throw Failure.invalidRange }
        let body = issue.units[range.start...range.end].joined(separator: "\n\n")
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
