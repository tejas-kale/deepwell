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
    static func blockID(_ i: Int) -> String { "block-\(i)" }

    let blocks: [ArticleBlock]
    /// While narration plays: the word and sentence to mark, and the words that seek when clicked.
    var overlay: NarrationOverlay?
    var onWord: (Int) -> Void = { _ in }
    /// The folder of the item file: relative image links (a magazine article's photos in `issues/<id>/`) resolve
    /// against it.
    var imageBase: URL?

    init(markdown: String) { blocks = ArticleBlocks.blocks(for: markdown) }
    public init(blocks: [ArticleBlock], overlay: NarrationOverlay?, imageBase: URL? = nil, onWord: @escaping (Int) -> Void) {
        self.blocks = blocks; self.overlay = overlay; self.imageBase = imageBase; self.onWord = onWord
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
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Self.groups(blocks)) { g in
                if g.tight, case .quote = g.blocks[0].1 {
                    quote(g.blocks)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(g.blocks, id: \.0) { i, block in blockView(i, block) }
                    }
                }
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == NarrationMark.scheme, let w = Int(url.host ?? "") else { return .systemAction }
            onWord(w)
            return .handled
        })
    }

    private func blockView(_ i: Int, _ block: ArticleBlock) -> some View {
        let mark = NarrationMark(overlay, block: i)
        return BlockView(block: block, mark: mark, imageBase: imageBase).equatable()
            // Anchor bounds are the block's real frame. A GeometryReader in the background is offered the scroll
            // view's flexible height and reports the whole article, which sent read-along to the bottom.
            .anchorPreference(key: SpokenWordAnchorKey.self, value: .bounds) { anchor in
                guard let f = mark?.wordFraction else { return nil }
                return SpokenWordAnchorKey.Mark(anchor: anchor, fraction: CGFloat(f))
            }
            .id(Self.blockID(i))
    }

    /// Consecutive quote lines form one quote: body-size serif italic beside an accent bar.
    private func quote(_ blocks: [(Int, ArticleBlock)]) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5).fill(Ayu.accent.opacity(0.7)).frame(width: 3)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(blocks, id: \.0) { i, b in blockView(i, b) }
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
    let block: ArticleBlock
    let mark: NarrationMark?
    let imageBase: URL?

    var body: some View {
        switch block {
        case .heading(let level, let text):
            inline(text).font(.system(level == 1 ? .title : level == 2 ? .title2 : .title3, design: .serif).bold()).padding(.top, 14)
        case .paragraph(let text):
            inline(text).font(MarkdownBody.bodyFont).lineSpacing(MarkdownBody.bodyLineSpacing)
        case .bullet(let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(indent == 0 ? "•" : "◦").foregroundStyle(.secondary)
                inline(text).lineSpacing(MarkdownBody.bodyLineSpacing)
            }
            .font(MarkdownBody.bodyFont)
            .padding(.leading, CGFloat(indent) * 22 + 6)
        case .numbered(let n, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 22, alignment: .trailing)
                inline(text).lineSpacing(MarkdownBody.bodyLineSpacing)
            }
            .font(MarkdownBody.bodyFont)
        case .quote(let text):
            inline(text).font(MarkdownBody.bodyFont.italic()).lineSpacing(MarkdownBody.bodyLineSpacing).foregroundStyle(.secondary)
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
            inline(text).font(.caption).foregroundStyle(.secondary).padding(.top, -8)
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

    /// While narrating, words are seek links: keep them in the text colour rather than the link tint.
    private func inline(_ s: String) -> some View {
        var a = ArticleBlocks.attributed(s)
        mark?.apply(to: &a)
        return Text(a)
            .tint(mark?.words != nil ? Ayu.text : Ayu.accent)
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
