import XCTest
@testable import DeepwellCapture

/// Ticket 20: what the iOS Share Extension does with a shared PDF/EPUB (copy only, no parsing).
final class IssueInboxTests: XCTestCase {
    func testEnqueueKeepsEditedTitleAndRejectsOtherFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("issue-inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src/issue.PDF")
        try FileManager.default.createDirectory(at: src.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: src)
        let inbox = IssueInbox(directory: dir.appendingPathComponent("MagazineInbox"))
        let queued = try inbox.enqueue(src, name: "The Atlantic: May/June")
        XCTAssertEqual(queued.pathExtension, "pdf")
        XCTAssertEqual(IssueInbox.originalTitle(of: queued), "The Atlantic  May June")
        XCTAssertEqual(inbox.pending().map(\.lastPathComponent), [queued.lastPathComponent])
        XCTAssertFalse(FileManager.default.fileExists(atPath: queued.path + ".tmp"))
        let txt = dir.appendingPathComponent("src/notes.txt")
        try Data().write(to: txt)
        XCTAssertThrowsError(try inbox.enqueue(txt))
    }

    func testEPUBChoicesSurviveTheFileCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("issue-inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let epub = dir.appendingPathComponent("Field Notes.epub")
        let bytes = Data("EPUB bytes".utf8)
        try bytes.write(to: epub)
        let inbox = IssueInbox(directory: dir.appendingPathComponent("MagazineInbox"))

        let book = try inbox.enqueue(epub, kind: .book)
        let issue = try inbox.enqueue(epub, kind: .magazine)
        XCTAssertNotEqual(book, issue)

        let reopenedInbox = IssueInbox(directory: inbox.directory)
        let pending = reopenedInbox.pending()
        XCTAssertEqual(Set(pending.map(\.lastPathComponent)), [book.lastPathComponent, issue.lastPathComponent])
        XCTAssertEqual(IssueInbox.kind(of: book), .book)
        XCTAssertEqual(IssueInbox.kind(of: issue), .magazine)
        for file in pending {
            XCTAssertEqual(IssueInbox.originalTitle(of: file), "Field Notes")
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }
}
