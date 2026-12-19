import SwiftUI
import DeepwellModel
import DeepwellIndex
import DeepwellNarration
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Small block-level Markdown renderer (headings, paragraphs, lists, quotes, code fences, rules, images, tables).
/// Inline styling (bold, italic, code, links) comes from AttributedString's Markdown parser.
/// Lists and quotes use the same serif body type as paragraphs; consecutive list items sit close together.
/// Blocks come from `ArticleBlocks`, the same parse narration uses, so the spoken word can be highlighted in place.
/// Each block is tagged `MarkdownBody.blockID(i)` for scrolling.
public struct MarkdownBody: View {
    static let bodyFont = Font.system(size: 17, design: .serif)
    static let bodyLineSpacing: CGFloat = 7
    static let listBadgeFont = Font.caption.weight(.semibold)
    static func citationFont(for style: TextBlockStyle) -> Font {
        Font.system(size: style.citationFontSize, weight: .medium)
    }
    static func blockID(_ i: Int) -> String { "block-\(i)" }

    static func styledAttributed(
        _ s: String,
        style: TextBlockStyle = .body,
        stylesListBadge: Bool = false,
        noteFragments: Set<String> = [],
        headingFragments: Set<String> = [],
        annotationMark: AnnotationBlockMark? = nil,
        mark: NarrationMark? = nil
    ) -> AttributedString {
        var a = ArticleBlocks.attributed(s)
        if stylesListBadge, let range = ArticleBlocks.listBadgeRange(in: s, attributed: a) {
            a[range].font = listBadgeFont
            a[range].backgroundColor = Ayu.accent.opacity(0.18)
        }
        let supFont = citationFont(for: style)
        for range in ArticleBlocks.citationRanges(in: a, noteFragments: noteFragments, headingFragments: headingFragments) {
            a[range].font = supFont
            a[range].baselineOffset = style.citationBaselineOffset
        }
        annotationMark?.apply(to: &a, attachLinks: mark?.words == nil)
        mark?.apply(to: &a)
        return a
    }

    let blocks: [ArticleBlock]
    /// While narration plays: the word and sentence to mark, and the words that seek when clicked.
    var overlay: NarrationOverlay?
    /// Saved highlights to tint in place.
    var annotations: AnnotationOverlay?
    /// Active jump request for an annotation passage, so `ScrollProgressView` can scroll to the passage's offset within the block.
    var scrollTarget: AnnotationScrollTarget?
    var tracksBookPosition = false
    var onWord: (Int) -> Void = { _ in }
    var onHighlight: ((AnnotationAnchor) -> Void)?
    var onAnnotate: ((AnnotationAnchor) -> Void)?
    var onSelectAnnotation: ((String) -> Void)?
    /// The folder of the item file: relative image links (a magazine article's photos in `issues/<id>/`) resolve
    /// against it.
    var imageBase: URL?
    @Environment(\.articleScroll) private var articleScroll

    init(markdown: String) { blocks = ArticleBlocks.blocks(for: markdown) }
    public init(blocks: [ArticleBlock], overlay: NarrationOverlay?, imageBase: URL? = nil,
                annotations: AnnotationOverlay? = nil,
                scrollTarget: AnnotationScrollTarget? = nil,
                tracksBookPosition: Bool = false,
                onHighlight: ((AnnotationAnchor) -> Void)? = nil,
                onAnnotate: ((AnnotationAnchor) -> Void)? = nil,
                onSelectAnnotation: ((String) -> Void)? = nil,
                onWord: @escaping (Int) -> Void) {
        self.blocks = blocks
        self.overlay = overlay
        self.imageBase = imageBase
        self.annotations = annotations
        self.scrollTarget = scrollTarget
        self.tracksBookPosition = tracksBookPosition
        self.onHighlight = onHighlight
        self.onAnnotate = onAnnotate
        self.onSelectAnnotation = onSelectAnnotation
        self.onWord = onWord
    }

    /// A run of blocks laid out together: list items and quote lines get tight spacing inside the group.
    private struct Run: Identifiable { let id: Int; let blocks: [(Int, ArticleBlock)]; let tight: Bool }

    private static func groups(_ blocks: [ArticleBlock]) -> [Run] {
        var out: [Run] = []
        var run: [(Int, ArticleBlock)] = []
        var runKind: Int?   // 0 list, 1 quote
        func flush() { if !run.isEmpty { out.append(Run(id: out.count, blocks: run, tight: true)); run = [] } }
        for (i, b) in blocks.enumerated() {
            let kind: Int? = switch b { case .bullet, .numbered: 0; case .quote: 1; default: nil }
            if let kind {
                if kind != runKind { flush() }
                runKind = kind; run.append((i, b))
            } else {
                flush(); runKind = nil
                out.append(Run(id: out.count, blocks: [(i, b)], tight: false))
            }
        }
        flush()
        return out
    }

    public var body: some View {
        let sectionTargets = ArticleBlocks.sectionTargets(in: blocks)
        let headingTargets = sectionTargets.filter { entry in
            if case .heading = blocks[entry.value] { return true }
            return false
        }
        let headingFragments = Set(headingTargets.keys)
        let noteFragments = Set(sectionTargets.keys).subtracting(headingFragments)
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Self.groups(blocks)) { g in
                if g.tight, case .quote = g.blocks[0].1 {
                    quote(g.blocks, sectionTargets: sectionTargets, noteFragments: noteFragments, headingFragments: headingFragments)
                } else {
                    let isContents = g.tight && ArticleBlocks.isContentsList(g.blocks.map(\.1), sectionTargets: headingTargets)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(g.blocks, id: \.0) { i, block in
                            blockView(
                                i,
                                block,
                                hidesListMarker: isContents,
                                sectionTargets: sectionTargets,
                                noteFragments: noteFragments,
                                headingFragments: headingFragments
                            )
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            if handleInternalURL(url, sectionTargets: sectionTargets) {
                return .handled
            }
            return .systemAction
        })
    }

    private func handleInternalURL(_ url: URL, sectionTargets: [String: Int]) -> Bool {
        if url.scheme == NarrationMark.scheme, let w = Int(url.host ?? "") {
            onWord(w)
            return true
        }
        if url.scheme == AnnotationBlockMark.scheme, let id = url.host?.removingPercentEncoding, !id.isEmpty {
            onSelectAnnotation?(id)
            return true
        }
        if let fragment = ArticleBlocks.sectionFragment(in: url) {
            guard let target = sectionTargets[fragment], let articleScroll else { return false }
            articleScroll.scroll(target)
            return true
        }
        return false
    }

    private func blockView(
        _ i: Int,
        _ block: ArticleBlock,
        hidesListMarker: Bool = false,
        sectionTargets: [String: Int] = [:],
        noteFragments: Set<String> = [],
        headingFragments: Set<String> = []
    ) -> some View {
        let mark = NarrationMark(overlay, block: i)
        let annotationMark = AnnotationBlockMark(annotations, block: i)
        let jumpFraction: CGFloat? = {
            guard let target = scrollTarget, target.blockIndex == i, let annotationMark else { return nil }
            let plain = Self.plainText(of: block)
            return annotationMark.passageFraction(for: target.annotationID, in: plain) ?? 0
        }()
        return BlockView(
            blockIndex: i,
            block: block,
            mark: mark,
            annotationMark: annotationMark,
            imageBase: imageBase,
            hidesListMarker: hidesListMarker,
            noteFragments: noteFragments,
            headingFragments: headingFragments,
            onHighlight: onHighlight,
            onAnnotate: onAnnotate,
            onInternalURL: { url in handleInternalURL(url, sectionTargets: sectionTargets) }
        ).equatable()
            // Anchor bounds are the block's real frame. A GeometryReader in the background is offered the scroll
            // view's flexible height and reports the whole article, which sent read-along to the bottom.
            .anchorPreference(key: SpokenWordAnchorKey.self, value: .bounds) { anchor in
                guard let f = mark?.wordFraction else { return nil }
                return SpokenWordAnchorKey.Mark(anchor: anchor, fraction: CGFloat(f))
            }
            .anchorPreference(key: AnnotationTargetAnchorKey.self, value: .bounds) { anchor in
                guard let target = scrollTarget, target.blockIndex == i else { return nil }
                return AnnotationTargetAnchorKey.Mark(anchor: anchor, fraction: jumpFraction ?? 0, targetID: target.id)
            }
            .anchorPreference(key: BookBlockAnchors.self, value: .bounds) { anchor in
                tracksBookPosition ? [i: anchor] : [:]
            }
            .id(Self.blockID(i))
    }

    private static func plainText(of block: ArticleBlock) -> String {
        let raw: String
        switch block {
        case .heading(_, let t, _), .paragraph(let t, _), .bullet(let t, _), .numbered(_, let t, _), .quote(let t), .caption(let t):
            raw = t
        case .code(let t):
            return t
        case .rule, .image, .table:
            return ""
        }
        return String(ArticleBlocks.attributed(raw).characters)
    }

    /// Consecutive quote lines form one quote: body-size serif italic beside an accent bar.
    private func quote(
        _ blocks: [(Int, ArticleBlock)],
        sectionTargets: [String: Int],
        noteFragments: Set<String>,
        headingFragments: Set<String>
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5).fill(Ayu.accent.opacity(0.7)).frame(width: 3)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(blocks, id: \.0) { i, b in
                    blockView(i, b, sectionTargets: sectionTargets, noteFragments: noteFragments, headingFragments: headingFragments)
                }
            }
        }
        .padding(.vertical, 2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One block's share of the narration overlay. `nil` fields mean "nothing to mark here".
struct NarrationMark: Equatable {
    static let scheme = "deepwell-word"

    var word: Range<Int>?
    var sentence: Range<Int>?
    /// Present while narrating: every narrated word in the block becomes a click target.
    var words: [Range<Int>: Int]?
    /// How far into the block the spoken word is (0...1, by characters): approximates its line.
    var wordFraction: Double?

    init?(_ overlay: NarrationOverlay?, block: Int) {
        guard let overlay else { return nil }
        word = overlay.word?.block == block ? overlay.word?.range : nil
        sentence = overlay.sentence[block]
        words = overlay.words[block].map { Dictionary($0.map { ($0.range, $0.index) }, uniquingKeysWith: { a, _ in a }) }
        if let w = word, let end = overlay.words[block]?.last?.range.upperBound, end > 0 {
            wordFraction = Double(w.lowerBound) / Double(end)
        }
    }

    /// The inline text with the sentence tinted, the word marked, and words as seek links.
    func apply(to a: inout AttributedString) {
        let chars = a.characters
        func range(_ r: Range<Int>) -> Range<AttributedString.Index>? {
            guard r.lowerBound >= 0, r.upperBound <= chars.count else { return nil }
            let lo = chars.index(chars.startIndex, offsetBy: r.lowerBound)
            return lo..<chars.index(lo, offsetBy: r.count)
        }
        if let words {
            for (r, w) in words {
                if let rr = range(r) { a[rr].link = URL(string: "\(Self.scheme)://\(w)") }
            }
        }
        if let s = sentence, let rr = range(s) { a[rr].backgroundColor = Ayu.accent.opacity(0.10) }
        if let w = word, let rr = range(w) { a[rr].backgroundColor = Ayu.accent.opacity(0.32) }
    }
}

/// One block. Equatable, so while narrating only the blocks whose marks change are redrawn.
private struct BlockView: View, Equatable {
    let blockIndex: Int
    let block: ArticleBlock
    let mark: NarrationMark?
    let annotationMark: AnnotationBlockMark?
    let imageBase: URL?
    let hidesListMarker: Bool
    let noteFragments: Set<String>
    let headingFragments: Set<String>
    let onHighlight: ((AnnotationAnchor) -> Void)?
    let onAnnotate: ((AnnotationAnchor) -> Void)?
    let onInternalURL: (URL) -> Bool

    static func == (lhs: BlockView, rhs: BlockView) -> Bool {
        lhs.blockIndex == rhs.blockIndex
            && lhs.block == rhs.block
            && lhs.mark == rhs.mark
            && lhs.annotationMark == rhs.annotationMark
            && lhs.imageBase == rhs.imageBase
            && lhs.hidesListMarker == rhs.hidesListMarker
            && lhs.noteFragments == rhs.noteFragments
            && lhs.headingFragments == rhs.headingFragments
            && (lhs.onHighlight != nil) == (rhs.onHighlight != nil)
    }

    var body: some View {
        switch block {
        case .heading(let level, let text, _):
            inline(text, style: .heading(level))
                .font(.system(level == 1 ? .title : level == 2 ? .title2 : .title3, design: .serif).bold())
                .padding(.top, 14)
        case .paragraph(let text, _):
            inline(text, style: .body)
                .font(MarkdownBody.bodyFont)
                .lineSpacing(MarkdownBody.bodyLineSpacing)
        case .bullet(let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !hidesListMarker { Text(indent == 0 ? "•" : "◦").foregroundStyle(.secondary) }
                inline(text, style: .body, stylesListBadge: true).lineSpacing(MarkdownBody.bodyLineSpacing)
            }
            .font(MarkdownBody.bodyFont)
            .padding(.leading, CGFloat(indent) * 22 + (hidesListMarker ? 0 : 6))
        case .numbered(let n, let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !hidesListMarker {
                    Text(n).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 22, alignment: .trailing)
                }
                inline(text, style: .body, stylesListBadge: true).lineSpacing(MarkdownBody.bodyLineSpacing)
            }
            .font(MarkdownBody.bodyFont)
            .padding(.leading, CGFloat(indent) * 22)
        case .quote(let text):
            inline(text, style: .quote)
                .font(MarkdownBody.bodyFont.italic())
                .lineSpacing(MarkdownBody.bodyLineSpacing)
                .foregroundStyle(.secondary)
        case .code(let text):
            Text(text).font(.system(.callout, design: .monospaced)).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        case .rule:
            Divider()
        case .image(let alt, let link):
            if let url = Self.resolve(link, against: imageBase), url.isFileURL {
                LocalImage(url: url, alt: alt)
            } else {
                RemoteImage(url: link, alt: alt)
            }
        case .caption(let text):
            inline(text, style: .caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, -8)
        case .table(let table):
            ArticleTableView(table: table)
        }
    }

    /// A relative link against the item file's folder; absolute links as they are.
    static func resolve(_ link: URL, against base: URL?) -> URL? {
        guard link.scheme == nil else { return link }
        guard let base else { return nil }
        return URL(string: link.relativeString, relativeTo: base)?.absoluteURL
    }

    private func styledAttributed(_ s: String, style: TextBlockStyle, stylesListBadge: Bool) -> AttributedString {
        MarkdownBody.styledAttributed(
            s,
            style: style,
            stylesListBadge: stylesListBadge,
            noteFragments: noteFragments,
            headingFragments: headingFragments,
            annotationMark: annotationMark,
            mark: mark
        )
    }

    /// While narrating, words are seek links: keep them in the text colour rather than the link tint.
    @ViewBuilder
    private func inline(_ s: String, style: TextBlockStyle, stylesListBadge: Bool = false) -> some View {
        let a = styledAttributed(s, style: style, stylesListBadge: stylesListBadge)
        if let onHighlight, let onAnnotate {
            SelectableTextBlock(
                blockIndex: blockIndex,
                attributed: a,
                style: style.withNarrationLinks(mark?.words != nil),
                onHighlight: onHighlight,
                onAnnotate: onAnnotate,
                onOpenURL: onInternalURL
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.firstTextBaseline) { dimensions in
                SelectableTextBlock.firstBaselineOffset(for: a, style: style, width: dimensions.width)
            }
        } else {
            Text(a)
                .tint(mark?.words != nil ? Ayu.text : Ayu.accent)
        }
    }
}

private struct ArticleTableView: View {
    let table: ArticleTable

    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(table.rows.indices, id: \.self) { row in
                    if row > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    GridRow {
                        ForEach(table.columns.indices, id: \.self) { column in
                            let alignment = table.columns[column]
                            Text(table.rows[row][column])
                                .fontWeight(row == 0 ? .semibold : nil)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .gridColumnAlignment(alignment == .right ? .trailing : alignment == .center ? .center : .leading)
                        }
                    }
                    .background(row == 0 ? Ayu.text.opacity(0.06) : .clear)
                }
            }
            .font(.system(.callout, design: .serif))
            .tint(Ayu.accent)
        }
    }
}

enum LocalImageLoader {
    /// Downloads an evicted iCloud image if needed, then reads its bytes with file coordination off the main thread.
    static func load(
        url: URL,
        downloader: UbiquitousDownloader = SystemUbiquitousDownloader(),
        timeout: TimeInterval = 30,
        pollInterval: TimeInterval = 0.2
    ) async -> Data? {
        do {
            try await ICloudPlaceholder.ensureLocal(url, downloader: downloader, timeout: timeout, pollInterval: pollInterval)
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> Data? in
            var out: Data?, err: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &err) {
                out = try? Data(contentsOf: $0)
            }
            return out
        }.value
    }
}

private func decodeRasterImage(_ data: Data) -> Image? {
    #if canImport(UIKit)
    UIImage(data: data).map { Image(uiImage: $0) }
    #else
    NSImage(data: data).map { Image(nsImage: $0) }
    #endif
}

private struct RemoteImage: View {
    let url: URL
    let alt: String

    @State private var image: Image?
    @State private var svgData: Data?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                // Some hosts refuse hot-linked images; offer the image itself instead of a dead end.
                Link(destination: url) {
                    Label(alt.isEmpty ? "Image unavailable. Open image" : "\(alt) (open image)", systemImage: "photo")
                }
                .font(.caption).foregroundStyle(.secondary)
            } else if let image {
                image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 6))
            } else if let data = svgData {
                SVGDataImage(data: data, alt: alt) { self.svgData = nil; failed = true }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(alt)
        .task(id: url) {
            image = nil
            svgData = nil
            failed = false
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                failed = true
                return
            }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    failed = true
                    return
                }
                if ArticleImageFormat.isSVG(url: url, mimeType: http.mimeType) {
                    svgData = data
                } else if let decoded = decodeRasterImage(data) {
                    image = decoded
                } else {
                    failed = true
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

/// An image file in the library. Downloads from iCloud if evicted, then reads with file coordination off the main thread.
private struct LocalImage: View {
    let url: URL
    let alt: String
    @State private var image: Image?
    @State private var svgData: Data?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Label(alt.isEmpty ? "Image unavailable" : alt, systemImage: "photo").font(.caption).foregroundStyle(.secondary)
            } else if let image {
                image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 6))
            } else if let data = svgData {
                SVGDataImage(data: data, alt: alt) { self.svgData = nil; failed = true }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(alt)
        .task(id: url) {
            image = nil
            svgData = nil
            failed = false
            let data = await LocalImageLoader.load(url: url)
            guard !Task.isCancelled else { return }
            guard let data else { failed = true; return }
            if ArticleImageFormat.isSVG(url: url, mimeType: nil) {
                svgData = data
            } else if let decoded = decodeRasterImage(data) {
                image = decoded
            } else {
                failed = true
            }
        }
    }
}

/// Coordinate space of the reader's scrolled content (set by `ScrollProgressView`).
let readerContentSpace = "reader-content"

/// Estimated y of the spoken word from the top of the article. Nil when nothing is being read, or the block's
/// frame couldn't be trusted (see `ReadAlongScroll`).
struct SpokenWordYKey: PreferenceKey {
    static var defaultValue: CGFloat?
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        // Always read the next value. Skipping the call drops later children and can leave a stale y behind.
        let next = nextValue()
        if let next { value = next }
    }
}

/// The block being read, as an anchor, plus how far the spoken word is through that block (0...1).
struct SpokenWordAnchorKey: PreferenceKey {
    struct Mark {
        var anchor: Anchor<CGRect>
        var fraction: CGFloat
    }

    static var defaultValue: Mark?
    static func reduce(value: inout Mark?, nextValue: () -> Mark?) {
        let next = nextValue()
        if value == nil { value = next }
    }
}

// MARK: Narration highlight input

/// What the reader marks while narration plays: the word, and the sentence around it, per block.
public struct NarrationOverlay: Equatable {
    var word: WordLocation?
    /// Block index -> `Character` range of the current sentence within that block.
    var sentence: [Int: Range<Int>]
    /// Block index -> (range, global word index) of every narrated word, for click-to-seek.
    var words: [Int: [(range: Range<Int>, index: Int)]]

    public static func == (a: Self, b: Self) -> Bool { a.word == b.word && a.sentence == b.sentence }

    public static func words(of script: NarrationScript) -> [Int: [(range: Range<Int>, index: Int)]] {
        var out: [Int: [(range: Range<Int>, index: Int)]] = [:]
        for (i, w) in script.words.enumerated() {
            if let l = w.location { out[l.block, default: []].append((l.range, i)) }
        }
        return out
    }

    public init(script: NarrationScript, current: Int?, words: [Int: [(range: Range<Int>, index: Int)]]) {
        self.words = words
        guard let current, script.words.indices.contains(current) else { word = nil; sentence = [:]; return }
        word = script.words[current].location
        var s: [Int: Range<Int>] = [:]
        for w in script.words[script.sentences[script.words[current].sentence]] {
            guard let l = w.location else { continue }
            let r = s[l.block] ?? l.range
            s[l.block] = min(r.lowerBound, l.range.lowerBound)..<max(r.upperBound, l.range.upperBound)
        }
        sentence = s
    }
}
