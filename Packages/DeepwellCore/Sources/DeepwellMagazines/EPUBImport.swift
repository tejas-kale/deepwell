import Foundation
import DeepwellLibrary
import DeepwellModel

/// Validates the EPUB and retains its bytes while the user confirms how to import it.
public struct EPUBImport: Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case book = "Book"
        case magazine = "Magazine issue"
    }

    public struct BookResult: Sendable {
        public let url: URL
        public let isNew: Bool
    }

    public let fileName: String
    public let guess: Kind
    private let zip: ZipArchive

    public init(_ source: URL) throws {
        fileName = source.lastPathComponent
        do {
            // Copy the bytes before releasing the file-open grant or showing the confirmation.
            let zip = try ZipArchive(data: Data(contentsOf: source))
            guard !zip.entries.values.contains(where: \.encrypted) else { throw ZipError.encrypted }
            try EPUBEncryption.check(zip)
            let (package, base) = try EPUBPackage.packageDocument(zip)
            let title = package.title ?? IssueExtractor.fallbackTitle(source)
            let spineBytes = package.spine.compactMap { package.manifest[$0] }.reduce(0) { count, href in
                count + (zip.entries[EPUBPackage.resolve(href, base: base)]?.size ?? 0)
            }
            self.zip = zip
            self.guess = Self.guessKind(title: title, metadata: package.metadata, spineBytes: spineBytes)
        } catch {
            throw EPUBImportError(fileName: source.lastPathComponent, cause: error)
        }
    }

    private func convertBook(id: String) throws -> (document: ItemDocument, chapters: [String], images: [String]) {
        do {
            let (package, texts, images) = try EPUBPackage.load(zip, imageFolder: "images", forBook: true)
            let title = package.title ?? (fileName as NSString).deletingPathExtension
            let metadata = package.metadata
            let contents = texts.indices.filter { !texts[$0].isEmpty }
            guard !contents.isEmpty else { throw ZipError.corrupt("empty spine") }
            // Validate images before any of the book is written.
            for path in images { _ = try zip.read(path) }

            let chapters = contents.enumerated().map { ordinal, i in
                let number = ordinal + 1
                let title = package.chapterTitles[i] ?? "Chapter \(number)"
                let prefix = String(format: "%02d", number)
                let slug = ItemFileWriter.slug(title)
                return BookChapter(title: title, fileName: "\(prefix)-\(slug).md",
                                   wordCount: MagazineService.wordCount(texts[i]))
            }
            let count = chapters.reduce(0) { $0 + $1.wordCount }
            var item = Item(id: id, type: .book, title: title,
                            author: metadata.creators.isEmpty ? nil : metadata.creators.joined(separator: ", "),
                            wordCount: count, issueID: id)
            item.bookDetails = BookDetails(description: metadata.description.map { HTMLText.plain($0) },
                                           subjects: metadata.subjects, chapters: chapters)
            let opening = bookOpening(contents: contents, package: package, texts: texts, chapters: chapters)
            return (ItemDocument(item: item, body: opening), contents.map { texts[$0] }, images)
        } catch {
            throw EPUBImportError(fileName: fileName, cause: error)
        }
    }

    public func stageMagazine(in library: URL) throws -> IssueStore.Ref {
        try IssueStore.stage(zip.data, fileName: fileName, format: .epub, intoLibrary: library)
    }

    /// The item file is published last, once the original and all the chapter files are present.
    public func saveBook(in library: URL) throws -> BookResult {
        let fm = FileManager.default
        let folder = BookFiles.folder(in: library)
        let id = IssueStore.contentID(zip.data)
        let url = folder.appendingPathComponent(id + ".md")
        let placeholder = folder.appendingPathComponent("." + url.lastPathComponent + ".icloud")
        if fm.fileExists(atPath: url.path) || fm.fileExists(atPath: placeholder.path) {
            return BookResult(url: url, isNew: false)
        }
        let (document, chapters, images) = try convertBook(id: id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var isNew = false
        try CoordinatedFile.coordinateWriting(url) { itemURL in
            guard !fm.fileExists(atPath: itemURL.path), !fm.fileExists(atPath: placeholder.path) else { return }
            let assets = BookFiles.assets(forItemAt: itemURL)
            let staging = folder.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: staging) }
            for (chapter, markdown) in Swift.zip(document.item.bookChapters, chapters) {
                try Data(markdown.utf8).write(to: staging.appendingPathComponent(chapter.fileName))
            }
            let imageFolder = staging.appendingPathComponent("images", isDirectory: true)
            for path in images {
                let destination = imageFolder.appendingPathComponent(path)
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try zip.read(path).write(to: destination)
            }
            try zip.data.write(to: staging.appendingPathComponent("original.epub"))
            // An interrupted earlier import may have left assets without an item file.
            if fm.fileExists(atPath: assets.path) { try fm.removeItem(at: assets) }
            try fm.moveItem(at: staging, to: assets)
            do {
                try Data(FrontmatterCodec.encode(document).utf8).write(to: itemURL, options: .atomic)
            } catch {
                try? fm.removeItem(at: assets)
                throw error
            }
            isNew = true
        }
        return BookResult(url: url, isNew: isNew)
    }

    private static func guessKind(title: String, metadata: EPUBMetadata, spineBytes: Int) -> Kind {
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

private func bookOpening(contents: [Int], package: EPUBPackage, texts: [String], chapters: [BookChapter]) -> String {
    let preliminary = #"^(?:cover|title[\s_-]*page|copyright|(?:table\s+of\s+)?contents|toc)(?:\s|[._-]|$)"#
    for (i, chapter) in zip(contents, chapters) where chapter.wordCount > 0 && !package.frontMatter[i] {
        let path = (package.units[i].path as NSString).lastPathComponent
        let firstLine = texts[i].split(separator: "\n").first.map(String.init) ?? ""
        if [chapter.title, firstLine, path].contains(where: {
            $0.range(of: preliminary, options: [.regularExpression, .caseInsensitive]) != nil
        }) { continue }
        return texts[i].split(separator: "\n").filter { !$0.hasPrefix("![") }
            .joined(separator: " ").split(whereSeparator: \.isWhitespace).prefix(2_000).joined(separator: " ")
    }
    return ""
}

public struct EPUBImportError: LocalizedError {
    let fileName: String
    let cause: Error

    public var errorDescription: String? { "Could not import \(fileName). \(failureReason ?? "")" }

    public var failureReason: String? {
        switch cause {
        case ZipError.encrypted: return "The EPUB contains encrypted content."
        case ZipError.notAZip: return "The file is not a readable ZIP archive."
        case ZipError.missing(let path): return "The EPUB is missing \(path)."
        case ZipError.corrupt(let part): return "The EPUB could not read \(part)."
        case ZipError.unsupportedMethod: return "The EPUB uses unsupported ZIP compression."
        default: return cause.localizedDescription
        }
    }
}

private final class EPUBEncryption: NSObject, XMLParserDelegate {
    private var algorithm: String?
    private var valid = true
    private var hasReference = false

    static func check(_ zip: ZipArchive) throws {
        guard zip.contains("META-INF/encryption.xml") else { return }
        let reader = EPUBEncryption()
        let parser = XMLParser(data: try zip.read("META-INF/encryption.xml"))
        parser.delegate = reader
        guard parser.parse(), reader.valid else { throw ZipError.encrypted }
    }

    func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String]) {
        switch n.split(separator: ":").last {
        case "EncryptedData":
            algorithm = nil
            hasReference = false
        case "EncryptionMethod":
            algorithm = a["Algorithm"]
        case "CipherReference":
            hasReference = true
            let path = a["URI"]?.removingPercentEncoding ?? ""
            let ext = (path as NSString).pathExtension.lowercased()
            let fontObfuscation = algorithm == "http://www.idpf.org/2008/embedding" ||
                algorithm == "http://ns.adobe.com/pdf/enc#RC"
            if !fontObfuscation || !["otf", "ttf", "woff", "woff2"].contains(ext) { valid = false }
        default: break
        }
    }

    func parser(_ p: XMLParser, didEndElement n: String, namespaceURI: String?, qualifiedName: String?) {
        if n.split(separator: ":").last == "EncryptedData", !hasReference { valid = false }
    }
}
