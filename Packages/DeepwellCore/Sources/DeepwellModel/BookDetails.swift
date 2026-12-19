import Foundation

public struct BookChapter: Codable, Equatable, Hashable, Sendable {
    public let title: String
    public let fileName: String
    public let wordCount: Int

    public init(title: String, fileName: String, wordCount: Int) {
        self.title = title
        self.fileName = fileName
        self.wordCount = wordCount
    }
}

/// A JSON flow mapping in the item's YAML frontmatter. Chapter file names are relative to the book's folder.
public struct BookDetails: Codable, Equatable, Sendable {
    public let description: String?
    public let subjects: [String]
    public let chapters: [BookChapter]
    public let cover: String?

    public init(description: String? = nil, subjects: [String] = [], chapters: [BookChapter], cover: String? = nil) {
        self.description = description
        self.subjects = subjects
        self.chapters = chapters
        self.cover = cover
    }
}

public extension Item {
    var bookDetails: BookDetails? {
        get {
            guard type == .book, let line = extraFrontmatter.first(where: { $0.hasPrefix("book:") }) else { return nil }
            let json = line.dropFirst("book:".count).trimmingCharacters(in: .whitespaces)
            return try? JSONDecoder().decode(BookDetails.self, from: Data(json.utf8))
        }
        set {
            extraFrontmatter.removeAll { $0.hasPrefix("book:") }
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else { return }
            extraFrontmatter.append("book: " + String(decoding: data, as: UTF8.self))
        }
    }

    var bookChapters: [BookChapter] { bookDetails?.chapters ?? [] }
}
