import Foundation
import DeepwellLibrary

/// Drains the file shares queued by the iOS Share Extension after the app gains access to the library.
public enum MobilePublicationIngestor {
    public struct Result: Sendable {
        public fileprivate(set) var books: [EPUBImport.BookResult] = []
        public fileprivate(set) var magazines: [IssueHandOff.Outcome] = []
        public fileprivate(set) var failures: [String] = []
    }

    public static func drain(inbox: IssueInbox, intoLibrary library: URL, device: String,
                             now: Date = Date(), onNewBook: (URL) -> Void = { _ in }) -> Result {
        let fm = FileManager.default
        var result = Result()
        for file in inbox.pending() where IssueInbox.kind(of: file) == .book {
            let name = IssueInbox.originalTitle(of: file) + "." + file.pathExtension
            do {
                let imported = try EPUBImport(file, fileName: name).saveBook(in: library)
                if imported.isNew { onNewBook(imported.url) }
                try? fm.removeItem(at: file)
                result.books.append(imported)
            } catch let error as EPUBImportError where error.cause is ZipError {
                // Refused files cannot succeed on retry. I/O failures stay queued for the next foreground.
                try? fm.removeItem(at: file)
                result.failures.append(error.localizedDescription)
            } catch {
                if let failure = error as? EPUBImportError {
                    result.failures.append(failure.localizedDescription)
                } else {
                    result.failures.append("Could not import \(name). \(error.localizedDescription)")
                }
            }
        }
        result.magazines = IssueHandOff.drain(inbox: inbox.directory, intoLibrary: library, device: device, now: now)
        return result
    }
}
