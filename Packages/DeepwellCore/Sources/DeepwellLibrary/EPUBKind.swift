import Foundation

public enum EPUBKind: String, CaseIterable, Sendable {
    case book = "Book"
    case magazine = "Magazine issue"

    /// Inspects the EPUB's package metadata for the share sheet. Import validates the file later.
    public static func guess(for source: URL, fallbackTitle: String) -> EPUBKind {
        // Limit individual metadata entries in the extension, which has a smaller memory budget than the app.
        guard let archive = try? ZipArchive(url: source) else { return .book }
        return (try? guess(in: archive, fallbackTitle: fallbackTitle, maxBytes: 2 * 1_024 * 1_024)) ?? .book
    }

    package static func guess(in zip: ZipArchive, fallbackTitle: String, maxBytes: Int? = nil) throws -> EPUBKind {
        let (package, base) = try EPUBPackageFile.packageDocument(zip, maxBytes: maxBytes)
        let spineBytes = package.spine.compactMap { package.manifest[$0] }.reduce(0) { count, href in
            count + (zip.entries[EPUBPackageFile.resolve(href, base: base)]?.size ?? 0)
        }
        return guessKind(title: package.title ?? fallbackTitle, metadata: package.metadata, spineBytes: spineBytes)
    }

    private static func guessKind(title: String, metadata: EPUBMetadata, spineBytes: Int) -> EPUBKind {
        let ids = metadata.identifiers
        if ids.contains(where: { $0.localizedCaseInsensitiveContains("issn") }) { return .magazine }
        let periodical = #"\b(magazine|monthly|quarterly|weekly|issue\s+\d+|vol(?:ume)?\.?\s+\d+)\b"#
        if ids.contains(where: { $0.localizedCaseInsensitiveContains("isbn") }) { return .book }
        if title.range(of: periodical, options: [.regularExpression, .caseInsensitive]) != nil { return .magazine }
        let date = #"\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+\d{4}\b"#
        if title.range(of: date, options: [.regularExpression, .caseInsensitive]) != nil { return .magazine }
        if ids.contains(where: {
            let identifier = $0.replacingOccurrences(of: #"[\s-]+"#, with: "", options: .regularExpression)
            return identifier.range(of: #"^(?:\d{9}[\dXx]|97[89]\d{10})$"#, options: .regularExpression) != nil
        }) { return .book }
        if spineBytes < 400_000, let publisher = metadata.publisher,
           publisher.range(of: periodical, options: [.regularExpression, .caseInsensitive]) != nil { return .magazine }
        return .book
    }
}
