import Foundation
import DeepwellLibrary
import DeepwellModel

/// Validates the EPUB and retains its bytes while the user confirms how to import it.
public struct EPUBImport: Sendable {
    public typealias Kind = EPUBKind

    public struct BookResult: Sendable {
        public let url: URL
        public let isNew: Bool
    }

    public let fileName: String
    public let guess: Kind
    private let zip: ZipArchive

    public init(_ source: URL, fileName: String? = nil) throws {
        self.fileName = fileName ?? source.lastPathComponent
        do {
            // Copy the bytes before releasing the file-open grant or showing the confirmation.
            let zip = try ZipArchive(data: Data(contentsOf: source))
            guard !zip.entries.values.contains(where: \.encrypted) else { throw ZipError.encrypted }
            try EPUBEncryption.check(zip)
            let fallbackTitle = fileName.map { ($0 as NSString).deletingPathExtension } ?? IssueExtractor.fallbackTitle(source)
            self.zip = zip
            self.guess = try Kind.guess(in: zip, fallbackTitle: fallbackTitle)
        } catch {
            throw EPUBImportError(fileName: self.fileName, cause: error)
        }
    }

    private func convertBook(id: String) throws -> (document: ItemDocument, chapters: [String], images: [String], cover: (zipPath: String, fileName: String)?) {
        do {
            let (package, texts, images) = try EPUBPackage.load(zip, imageFolder: "images", forBook: true)
            let title = package.title ?? (fileName as NSString).deletingPathExtension
            let metadata = package.metadata
            let contents = texts.indices.filter { !texts[$0].isEmpty }
            guard !contents.isEmpty else { throw ZipError.corrupt("empty spine") }
            // Validate images and cover before any of the book is written.
            for path in images { _ = try zip.read(path) }
            let cover: (zipPath: String, fileName: String)?
            if let coverPath = package.coverImagePath {
                _ = try zip.read(coverPath)
                let ext = (coverPath as NSString).pathExtension.lowercased()
                let cleanExt = ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                let coverFileName = cleanExt.isEmpty ? "cover" : "cover.\(cleanExt)"
                cover = (coverPath, coverFileName)
            } else {
                cover = nil
            }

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
                                           subjects: metadata.subjects, chapters: chapters, cover: cover?.fileName)
            let opening = bookOpening(contents: contents, package: package, texts: texts, chapters: chapters)
            return (ItemDocument(item: item, body: opening), contents.map { texts[$0] }, images, cover)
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
        let (document, chapters, images, cover) = try convertBook(id: id)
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
            if let cover {
                try zip.read(cover.zipPath).write(to: staging.appendingPathComponent(cover.fileName))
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
