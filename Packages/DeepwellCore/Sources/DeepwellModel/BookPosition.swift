import Foundation

/// A zero-based location in a book's rendered Markdown, with the corresponding word offset in the chapter.
public struct BookPosition: Codable, Equatable, Sendable {
    public let chapter: Int
    public let block: Int?
    public let fraction: Double
    public let wordOffset: Int

    public init(chapter: Int, block: Int? = nil, fraction: Double = 0, wordOffset: Int = 0) {
        self.chapter = chapter
        self.block = block
        self.fraction = fraction
        self.wordOffset = wordOffset
    }

    private enum CodingKeys: String, CodingKey {
        case chapter, block, fraction
        case wordOffset = "word_offset"
    }

    package var isValid: Bool {
        chapter >= 0 && (block ?? 0) >= 0 && (0...1).contains(fraction) && wordOffset >= 0
    }

    /// The sum of the earlier chapters and the words passed in this chapter, as a fraction of the book.
    public func progress(in chapters: [BookChapter]) -> Double {
        let counts = wordCounts(in: chapters)
        return counts.total > 0 ? counts.read / counts.total : 0
    }

    public func remainingWords(in chapters: [BookChapter]) -> Double {
        let counts = wordCounts(in: chapters)
        return counts.total - counts.read
    }

    private func wordCounts(in chapters: [BookChapter]) -> (read: Double, total: Double) {
        let validChapter = chapters.indices.contains(chapter)
        var read = 0.0
        var total = 0.0
        for (index, chapter) in chapters.enumerated() {
            let count = max(0, chapter.wordCount)
            total += Double(count)
            if validChapter {
                if index < self.chapter { read += Double(count) }
                if index == self.chapter { read += Double(min(max(0, wordOffset), count)) }
            }
        }
        return (read, total)
    }
}

public extension Item {
    /// A JSON mapping in YAML frontmatter, independent of the chapter metadata so older clients keep both.
    var bookPosition: BookPosition? {
        get {
            guard type == .book,
                  let line = extraFrontmatter.first(where: { $0.hasPrefix("book_position:") }),
                  let position = try? JSONDecoder().decode(BookPosition.self, from: Data(line.dropFirst("book_position:".count).utf8)),
                  position.isValid else { return nil }
            return position
        }
        set {
            guard type == .book else { return }
            if let newValue, newValue.isValid {
                guard bookPosition != newValue else { return }
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                guard let data = try? encoder.encode(newValue) else { return }
                extraFrontmatter.removeAll { $0.hasPrefix("book_position:") }
                extraFrontmatter.append("book_position: " + String(decoding: data, as: UTF8.self))
            } else {
                extraFrontmatter.removeAll { $0.hasPrefix("book_position:") }
            }
        }
    }
}
