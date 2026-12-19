import SwiftUI
import DeepwellModel

struct BookBlockAnchors: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Reads the word position at the top of the viewport, using each rendered block's own bounds.
/// Also supports read-along narration scrolling and jumping to a highlighted passage within the chapter.
public struct BookChapterScroll<Header: View, Footer: View>: View {
    private let start: BookPosition
    private let blocks: [ArticleBlock]
    private let offsets: BookWordOffsets
    private let imageBase: URL
    private let narrationOverlay: NarrationOverlay?
    private let following: Bool
    private let annotations: AnnotationOverlay?
    private let scrollTarget: AnnotationScrollTarget?
    private let onConsumeScrollTarget: ((UUID) -> Void)?
    private let bottomInset: CGFloat
    private let onUserScroll: () -> Void
    private let onHighlight: ((AnnotationAnchor) -> Void)?
    private let onAnnotate: ((AnnotationAnchor) -> Void)?
    private let onSelectAnnotation: ((String) -> Void)?
    private let onWord: (Int) -> Void
    private let onPosition: (BookPosition, Bool) -> Void
    private let header: Header
    private let footer: Footer

    @State private var scroller = NativeScroller()
    @State private var attached = false
    @State private var metrics: BookScrollMetrics?
    @State private var didRestore = false
    @State private var restoredOffset: CGFloat?
    @State private var movedByReader = false
    @State private var wordY: CGFloat?
    @State private var lastFollowTarget: CGFloat?
    @State private var handledAnnotationJumpID: UUID?

    public init(start: BookPosition, blocks: [ArticleBlock], wordCount: Int, imageBase: URL,
                narrationOverlay: NarrationOverlay? = nil,
                following: Bool = false,
                annotations: AnnotationOverlay? = nil,
                scrollTarget: AnnotationScrollTarget? = nil,
                onConsumeScrollTarget: ((UUID) -> Void)? = nil,
                bottomInset: CGFloat = 0,
                onUserScroll: @escaping () -> Void = {},
                onHighlight: ((AnnotationAnchor) -> Void)? = nil,
                onAnnotate: ((AnnotationAnchor) -> Void)? = nil,
                onSelectAnnotation: ((String) -> Void)? = nil,
                onWord: @escaping (Int) -> Void = { _ in },
                onPosition: @escaping (BookPosition, Bool) -> Void,
                @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.start = start
        self.blocks = blocks
        self.offsets = BookWordOffsets(blocks: blocks, chapterWords: wordCount)
        self.imageBase = imageBase
        self.narrationOverlay = narrationOverlay
        self.following = following
        self.annotations = annotations
        self.scrollTarget = scrollTarget
        self.onConsumeScrollTarget = onConsumeScrollTarget
        self.bottomInset = bottomInset
        self.onUserScroll = onUserScroll
        self.onHighlight = onHighlight
        self.onAnnotate = onAnnotate
        self.onSelectAnnotation = onSelectAnnotation
        self.onWord = onWord
        self.onPosition = onPosition
        self.header = header()
        self.footer = footer()
    }

    public var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        MarkdownBody(
                            blocks: blocks,
                            overlay: narrationOverlay,
                            imageBase: imageBase,
                            annotations: annotations,
                            scrollTarget: scrollTarget,
                            tracksBookPosition: true,
                            onHighlight: onHighlight,
                            onAnnotate: onAnnotate,
                            onSelectAnnotation: onSelectAnnotation,
                            onWord: onWord
                        )
                        footer
                    }
#if os(iOS)
                    .padding(.horizontal, 20).padding(.vertical, 24)
#else
                    .padding(.horizontal, 32).padding(.vertical, 40)
#endif
                    .padding(.bottom, bottomInset)
                    .frame(maxWidth: 700, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .environment(\.articleScroll, ArticleScrollAction { index in
                        movedByReader = true
                        onUserScroll()
                        proxy.scrollTo(MarkdownBody.blockID(index), anchor: .top)
                    })
                    .backgroundPreferenceValue(BookBlockAnchors.self) { anchors in
                        GeometryReader { geometry in
                            Color.clear.preference(key: BookScrollMetricsKey.self, value: BookScrollMetrics(
                                offset: -geometry.frame(in: .named("book-chapter")).minY,
                                height: geometry.size.height,
                                viewport: viewport.size.height,
                                blocks: anchors.mapValues { geometry[$0] }
                            ))
                        }
                    }
                    .backgroundPreferenceValue(SpokenWordAnchorKey.self) { spoken in
                        GeometryReader { g in
                            let wordY: CGFloat? = spoken.flatMap { mark in
                                let frame = g[mark.anchor]
                                return ReadAlongScroll.wordY(blockMinY: frame.minY, blockHeight: frame.height,
                                                             wordFraction: mark.fraction, contentHeight: g.size.height)
                            }
                            Color.clear.preference(key: SpokenWordYKey.self, value: wordY)
                        }
                    }
                    .backgroundPreferenceValue(AnnotationTargetAnchorKey.self) { targetMark in
                        GeometryReader { g in
                            let targetY: CGFloat? = targetMark.flatMap { mark in
                                let frame = g[mark.anchor]
                                return AnnotationScrollPosition.targetOffset(
                                    blockMinY: frame.minY,
                                    blockHeight: frame.height,
                                    passageFraction: mark.fraction,
                                    viewport: viewport.size.height,
                                    contentHeight: g.size.height
                                )
                            }
                            Color.clear
                                .onChange(of: targetMark?.targetID, initial: true) { _, newID in
                                    guard let newID, newID != handledAnnotationJumpID, let y = targetY else { return }
                                    handledAnnotationJumpID = newID
                                    movedByReader = true
                                    onUserScroll()
                                    DispatchQueue.main.async {
                                        _ = scroller.scroll(to: y, force: true)
                                        onConsumeScrollTarget?(newID)
                                    }
                                }
                        }
                    }
                    .background(ScrollViewFinder(scroller: scroller, onUserScroll: {
                        movedByReader = true
                        restoredOffset = nil
                        onUserScroll()
                    }, onAttach: {
                        attached = true
                        restoreIfReady(proxy: proxy)
                    }))
                }
                .coordinateSpace(name: "book-chapter")
                .onPreferenceChange(SpokenWordYKey.self) { y in
                    wordY = y
                    keepWordInView(force: false)
                }
                .onChange(of: following) { _, now in
                    if now {
                        keepWordInView(force: true)
                    } else {
                        lastFollowTarget = nil
                    }
                }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    movedByReader = true
                    onUserScroll()
                    DispatchQueue.main.async {
                        if handledAnnotationJumpID != target.id {
                            handledAnnotationJumpID = target.id
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(MarkdownBody.blockID(target.blockIndex), anchor: .top)
                            }
                            onConsumeScrollTarget?(target.id)
                        }
                    }
                }
                .onPreferenceChange(BookScrollMetricsKey.self) { new in
                    guard let new else { return }
                    let old = metrics
                    metrics = new
                    if !didRestore {
                        restoreIfReady(proxy: proxy)
                        return
                    }
                    guard let old else { return }
                    let sameSize = abs(new.height - old.height) < 1 && abs(new.viewport - old.viewport) < 1
                    if !movedByReader, scrollTarget == nil, let block = start.block, !sameSize || new.blocks[block] != old.blocks[block] {
                        // Images and window resizing can move the saved block after the first layout.
                        scrollToStart(in: new)
                        return
                    }
                    let reachedEnd = sameSize && new.maxOffset > 1 && new.maxOffset - new.clampedOffset < 1
                        && new.maxOffset - old.clampedOffset >= 1
                    guard reachedEnd || abs(new.clampedOffset - old.clampedOffset) > 0.5 else {
                        keepWordInView(force: false)
                        return
                    }
                    if let restoredOffset, abs(new.clampedOffset - restoredOffset) < 2 {
                        self.restoredOffset = nil
                        return
                    }
                    self.restoredOffset = nil
                    guard sameSize else { return }
                    movedByReader = true
                    let location = new.position(at: new.clampedOffset, chapter: start.chapter, offsets: offsets)
                    onPosition(location, reachedEnd)
                    keepWordInView(force: false)
                }
            }
        }
    }

    private func restoreIfReady(proxy: ScrollViewProxy) {
        guard attached, let metrics, metrics.height > 0, metrics.viewport > 0, !didRestore,
              blocks.isEmpty || !metrics.blocks.isEmpty else { return }
        didRestore = true
        if let target = scrollTarget {
            movedByReader = true
            DispatchQueue.main.async {
                if handledAnnotationJumpID != target.id {
                    handledAnnotationJumpID = target.id
                    proxy.scrollTo(MarkdownBody.blockID(target.blockIndex), anchor: .top)
                    onConsumeScrollTarget?(target.id)
                }
            }
        } else {
            scrollToStart(in: metrics)
        }
        keepWordInView(force: false)
    }

    private func scrollToStart(in metrics: BookScrollMetrics) {
        guard let index = start.block, let block = metrics.blocks[index] else { return }
        let target = min(block.minY + block.height * start.fraction, metrics.maxOffset)
        restoredOffset = target
        _ = scroller.scroll(to: target, animated: false)
    }

    private func keepWordInView(force: Bool) {
        guard following, let y = wordY, let metrics else { return }
        guard let target = ReadAlongScroll.targetOffset(wordY: y, viewport: metrics.viewport, contentHeight: metrics.height,
                                                         currentOffset: metrics.clampedOffset, force: force) else { return }
        if !force, let lastFollowTarget, abs(lastFollowTarget - target) < 4 { return }
        if scroller.scroll(to: target, force: force) {
            lastFollowTarget = target
        }
    }
}

private struct BookScrollMetricsKey: PreferenceKey {
    static let defaultValue: BookScrollMetrics? = nil

    static func reduce(value: inout BookScrollMetrics?, nextValue: () -> BookScrollMetrics?) {
        value = nextValue() ?? value
    }
}

private struct BookScrollMetrics: Equatable {
    let offset: CGFloat
    let height: CGFloat
    let viewport: CGFloat
    let blocks: [Int: CGRect]

    var maxOffset: CGFloat { max(0, height - viewport) }
    var clampedOffset: CGFloat { min(max(0, offset), maxOffset) }

    func position(at y: CGFloat, chapter: Int, offsets: BookWordOffsets) -> BookPosition {
        // Keep the text block immediately above the top edge when it falls in the space between blocks.
        guard let block = blocks.lazy.filter({ $0.value.minY <= y }).max(by: { $0.key < $1.key }) else {
            return BookPosition(chapter: chapter)
        }
        let fraction = min(max((y - block.value.minY) / max(block.value.height, 1), 0), 1)
        let rounded = (fraction * 1_000).rounded() / 1_000
        return BookPosition(chapter: chapter, block: block.key, fraction: rounded,
                            wordOffset: offsets.words(before: block.key, fraction: rounded))
    }
}

/// Maps visible text to the chapter's imported count, which also includes Markdown punctuation and the chapter title.
struct BookWordOffsets {
    private let prefix: [Int]
    private let chapterWords: Int

    init(blocks: [ArticleBlock], chapterWords: Int) {
        var prefix = [0]
        for block in blocks {
            let count: Int
            switch block {
            case .code(let text):
                count = Self.count(text)
            case .table(let table):
                count = table.rows.reduce(0) { count, row in
                    count + row.reduce(0) { $0 + Self.count(String($1.characters)) }
                }
            default:
                count = block.inlineMarkdown.map { Self.count(ArticleBlocks.plainText($0)) } ?? 0
            }
            prefix.append(prefix[prefix.count - 1] + count)
        }
        self.prefix = prefix
        self.chapterWords = max(0, chapterWords)
    }

    func words(before block: Int, fraction: Double) -> Int {
        guard prefix.indices.dropLast().contains(block), let total = prefix.last, total > 0 else { return 0 }
        let withinBlock = Double(prefix[block + 1] - prefix[block]) * fraction
        let ratio = (Double(prefix[block]) + withinBlock) / Double(total)
        if ratio >= 1 { return chapterWords }
        return Int(Double(chapterWords) * ratio)
    }

    private static func count(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}
