import Foundation

/// A one-line status for a settings footer: the newest of several dated status strings, cut to its first sentence.
public enum StatusLine {
    /// The newest status that has both text and a date, as one sentence; nil when there is none.
    public static func latest(_ candidates: [(status: String?, date: Date?)]) -> String? {
        let dated = candidates.compactMap { c in c.status.flatMap { s in c.date.map { (s, $0) } } }
        return dated.max { $0.1 < $1.1 }.map { firstSentence($0.0) }
    }

    /// Text up to and including the first ".", "!" or "?" that ends a word (followed by whitespace or the end),
    /// so "3.8" does not end it and a "; " clause stays in. Text with no terminator comes back trimmed.
    public static func firstSentence(_ text: String) -> String {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if ".!?".contains(s[i]), next == s.endIndex || s[next].isWhitespace { return String(s[...i]) }
            i = next
        }
        return s
    }
}
