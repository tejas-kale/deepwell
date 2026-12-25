import Foundation

/// The one place words become minutes, so the reader header and the focus list always agree.
public enum ReadingTime {
    /// An item's whole length, whatever has been read: `duration_minutes`, else its words at the given speed, rounded
    /// up. Nil if neither is known.
    public static func fullMinutes(_ item: Item, wordsPerMinute: Int) -> Int? {
        if let duration = item.durationMinutes, duration > 0 { return duration }
        guard let words = item.wordCount, words > 0 else { return nil }
        return (words - 1) / max(1, wordsPerMinute) + 1
    }

    /// What the reader header says: "12 min read", or "340 min left" for a book. Nil if the length is unknown.
    public static func label(_ item: Item, wordsPerMinute: Int) -> String? {
        if item.type == .book {
            let chapters = item.bookChapters
            guard chapters.contains(where: { $0.wordCount > 0 }) else { return nil }
            let position = item.bookPosition ?? BookPosition(chapter: 0)
            let remaining = item.status == .done ? 0 : position.remainingWords(in: chapters)
            let minutes = (remaining / Double(max(1, wordsPerMinute))).rounded(.up)
            return "\(minutes.formatted(.number.precision(.fractionLength(0)))) min left"
        }
        return fullMinutes(item, wordsPerMinute: wordsPerMinute).map { "\($0) min read" }
    }
}
