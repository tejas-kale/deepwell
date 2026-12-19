import Foundation
import DeepwellLibrary

/// Drains the file shares queued by the iOS Share Extension after the app gains access to the library.
public enum MobilePublicationIngestor {
    public struct Result: Sendable {
        public fileprivate(set) var books: [EPUBImport.BookResult] = []
        public fileprivate(set) var magazines: [IssueHandOff.Outcome] = []
        public fileprivate(set) var refusals: [String] = []
        public fileprivate(set) var retryMessages: [String] = []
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
            } catch {
                let importError = error as? EPUBImportError
                let message = importError?.localizedDescription ?? "Could not import \(name). \(error.localizedDescription)"
                if importError?.cause is ZipError {
                    // Refused files cannot succeed on retry.
                    try? fm.removeItem(at: file)
                    result.refusals.append(message)
                } else {
                    result.retryMessages.append(message + " Deepwell will retry when you next open the app.")
                }
            }
        }
        result.magazines = IssueHandOff.drain(inbox: inbox.directory, intoLibrary: library, device: device, now: now)
        return result
    }
}
