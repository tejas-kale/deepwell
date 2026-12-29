import Foundation
import DeepwellLibrary
import DeepwellModel

public enum ArticleReimport {
    public enum Failure: LocalizedError, Equatable {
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

    public struct Chapter: Sendable {
        public let body: String
        let position: ClosedRange<Int>?
        let hasUnlistedSections: Bool
    }

    public static func chapter(_ saved: ItemDocument, in library: URL) throws -> Chapter {
        let item = saved.item
        guard let id = item.issueID, let url = IssueStore.url(for: id, in: library) else {
            throw Failure.missingIssue
        }
        let issue = try IssueExtractor.extract(url, imageFolder: IssueStore.imageLink(for: id))
        let range = try IssuePosition.resolve(saved, units: issue.units, legacyStarts: issue.legacyStarts)
        let body = issue.units[range].joined(separator: "\n\n")
        guard MagazineService.wordCount(body) > 0 else { throw Failure.empty }
        try IssueStore.copyImages(of: issue, from: url, issueID: id, intoLibrary: library)
        let savedRange = IssuePosition.read(item).map { $0.start...$0.end }
        let needsPositionUpdate = (savedRange != range)
            || (issue.hasUnlistedSections && !item.extraFrontmatter.contains(IssuePosition.sectionMarker))
        return Chapter(body: body,
                       position: needsPositionUpdate ? range : nil,
                       hasUnlistedSections: issue.hasUnlistedSections)
    }

    /// Only the caller writes the result. A stuck script can ignore cancellation
    /// without delaying the caller or committing a late result.
    public static func importWeb(_ original: ItemDocument, at url: URL, timeout: Duration = .seconds(45),
                                 extract: @escaping @MainActor @Sendable () async throws -> String) async throws {
        let results = AsyncThrowingStream<String, Error>.makeStream()
        let worker = Task { @MainActor in
            do {
                results.continuation.yield(try await extract())
            } catch {
                results.continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            results.continuation.finish(throwing: URLError(.timedOut))
        }
        defer {
            worker.cancel()
            timer.cancel()
            results.continuation.finish()
        }
        var iterator = results.stream.makeAsyncIterator()
        guard let body = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        try await Task.detached {
            try replace(original, at: url, with: body)
        }.value
    }

    public static func replace(_ original: ItemDocument, at url: URL, with chapter: Chapter) throws {
        try replace(original, at: url, with: chapter.body,
                    position: chapter.position, hasUnlistedSections: chapter.hasUnlistedSections)
    }

    public static func replace(_ original: ItemDocument, at url: URL, with body: String) throws {
        try replace(original, at: url, with: body, position: nil, hasUnlistedSections: false)
    }

    private static func replace(_ original: ItemDocument, at url: URL, with body: String,
                                position: ClosedRange<Int>?, hasUnlistedSections: Bool) throws {
        let count = MagazineService.wordCount(body)
        guard count > 0 else { throw Failure.empty }
        try CoordinatedFile.update(url) { text in
            var current = try FrontmatterCodec.decode(text)
            guard current.item.id == original.item.id, current.body == original.body else { throw Failure.changed }
            if let position {
                IssuePosition.write(start: position.lowerBound, end: position.upperBound,
                                    to: &current.item, hasUnlistedSections: hasUnlistedSections)
            }
            current.body = body
            current.item.wordCount = count
            return FrontmatterCodec.encode(current)
        }
    }
}
