import SwiftUI
import DeepwellModel

/// A request for `ScrollProgressView` or `BookChapterScroll` to scroll directly to an annotated block.
public struct AnnotationScrollTarget: Equatable, Sendable {
    public let id: UUID
    public let blockIndex: Int
    public let annotationID: String?
    public let chapter: Int?

    public init(id: UUID = UUID(), blockIndex: Int, annotationID: String? = nil, chapter: Int? = nil) {
        self.id = id
        self.blockIndex = blockIndex
        self.annotationID = annotationID
        self.chapter = chapter
    }
}

/// Converts between native UTF-16 `NSRange` selections (`UITextView` / `NSTextView`) and `Character` ranges
/// used in `AnnotationAnchor` and `AttributedString`.
public enum AnnotationTextRange {
    public static func anchor(blockIndex: Int, utf16Range: NSRange, in text: String) -> AnnotationAnchor? {
        guard utf16Range.location != NSNotFound, utf16Range.length > 0,
              let swiftRange = Range(utf16Range, in: text) else { return nil }
        let start = text.distance(from: text.startIndex, to: swiftRange.lowerBound)
        let end = text.distance(from: text.startIndex, to: swiftRange.upperBound)
        guard end > start else { return nil }
        let quote = String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return nil }
        return AnnotationAnchor(blockIndex: blockIndex, start: start, end: end, quote: quote)
    }

    public static func characterRange(for anchor: AnnotationAnchor, in text: String) -> Range<Int>? {
        let count = text.count
        if let r = anchor.range, r.upperBound <= count {
            let lo = text.index(text.startIndex, offsetBy: r.lowerBound)
            let hi = text.index(text.startIndex, offsetBy: r.upperBound)
            let slice = String(text[lo..<hi]).trimmingCharacters(in: .whitespacesAndNewlines)
            if anchor.quote.isEmpty || slice == anchor.quote {
                return r
            }
        }
        guard !anchor.quote.isEmpty, let found = text.range(of: anchor.quote) else {
            if let r = anchor.range, r.upperBound <= count { return r }
            return nil
        }
        let lo = text.distance(from: text.startIndex, to: found.lowerBound)
        let hi = text.distance(from: text.startIndex, to: found.upperBound)
        return lo..<hi
    }
}

/// Saved highlights to display across the blocks of an article.
public struct AnnotationOverlay: Equatable, Sendable {
    public struct Span: Equatable, Sendable {
        public let annotationID: String
        public let anchor: AnnotationAnchor
        public let hasNote: Bool

        public init(annotationID: String, anchor: AnnotationAnchor, hasNote: Bool) {
            self.annotationID = annotationID
            self.anchor = anchor
            self.hasNote = hasNote
        }
    }

    public var spansByBlock: [Int: [Span]]
    public var focusedAnnotationID: String?

    public init(annotations: [Annotation], focusedAnnotationID: String? = nil, chapter: Int? = nil) {
        var map: [Int: [Span]] = [:]
        for ann in annotations where !ann.isDeleted {
            guard let anchor = ann.anchor else { continue }
            if let chapter, anchor.chapter != chapter { continue }
            map[anchor.blockIndex, default: []].append(Span(annotationID: ann.id, anchor: anchor, hasNote: ann.hasNote))
        }
        self.spansByBlock = map
        self.focusedAnnotationID = focusedAnnotationID
    }
}

/// Computes the vertical scroll offset that places a highlighted passage comfortably in view,
/// even when the containing paragraph is taller than the viewport.
public enum AnnotationScrollPosition {
    /// Target offset (0...maxScroll) placing the passage's estimated y at 28% from the top of the viewport.
    public static func targetOffset(
        blockMinY: CGFloat,
        blockHeight: CGFloat,
        passageFraction: CGFloat,
        viewport: CGFloat,
        contentHeight: CGFloat
    ) -> CGFloat? {
        guard blockMinY.isFinite, blockHeight.isFinite, passageFraction.isFinite,
              viewport.isFinite, contentHeight.isFinite,
              viewport > 0, contentHeight > 0 else { return nil }
        let clampedFraction = min(max(passageFraction, 0), 1)
        let passageY = blockMinY + max(0, blockHeight) * clampedFraction
        let maxOffset = max(0, contentHeight - viewport)
        return min(max(passageY - viewport * 0.28, 0), maxOffset)
    }
}

/// The block containing the requested annotation jump, as an anchor, plus the passage's fraction through that block.
struct AnnotationTargetAnchorKey: PreferenceKey {
    struct Mark {
        var anchor: Anchor<CGRect>
        var fraction: CGFloat
        var targetID: UUID
    }

    static var defaultValue: Mark?
    static func reduce(value: inout Mark?, nextValue: () -> Mark?) {
        let next = nextValue()
        if value == nil { value = next }
    }
}

/// One block's share of `AnnotationOverlay`.
struct AnnotationBlockMark: Equatable {
    static let scheme = "deepwell-annotation"

    var spans: [AnnotationOverlay.Span]
    var focusedAnnotationID: String?

    init?(_ overlay: AnnotationOverlay?, block: Int) {
        guard let overlay, let spans = overlay.spansByBlock[block], !spans.isEmpty else { return nil }
        self.spans = spans
        self.focusedAnnotationID = overlay.focusedAnnotationID
    }

    func passageFraction(for annotationID: String?, in text: String) -> CGFloat? {
        guard !text.isEmpty else { return nil }
        let span = annotationID.flatMap { id in spans.first { $0.annotationID == id } } ?? spans.first
        guard let span, let r = AnnotationTextRange.characterRange(for: span.anchor, in: text) else { return nil }
        return CGFloat(r.lowerBound) / CGFloat(max(1, text.count))
    }

    func apply(to a: inout AttributedString, attachLinks: Bool) {
        let plain = String(a.characters)
        let chars = a.characters
        for span in spans {
            guard let r = AnnotationTextRange.characterRange(for: span.anchor, in: plain),
                  r.lowerBound >= 0, r.upperBound <= chars.count else { continue }
            let lo = chars.index(chars.startIndex, offsetBy: r.lowerBound)
            let hi = chars.index(lo, offsetBy: r.count)
            let isFocused = span.annotationID == focusedAnnotationID
            a[lo..<hi].backgroundColor = isFocused ? Ayu.orange.opacity(0.42) : Ayu.orange.opacity(0.22)
            if attachLinks, let encoded = span.annotationID.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed),
               let url = URL(string: "\(Self.scheme)://\(encoded)") {
                a[lo..<hi].link = url
            }
        }
    }
}
