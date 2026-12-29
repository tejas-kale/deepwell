import Foundation
import CryptoKit
import DeepwellModel

/// Where a narrated word sits in the reader: the index into `ArticleBlocks.blocks(for:)` and a range of `Character`
/// offsets into that block's `ArticleBlocks.plainText`.
public struct WordLocation: Equatable, Hashable, Sendable {
    public var block: Int
    public var range: Range<Int>
    public init(block: Int, range: Range<Int>) { self.block = block; self.range = range }
}

/// Semantic block kind for a spoken word, used to distinguish prose, list items, blockquotes, and diagram narrations.
public enum ScriptBlockKind: String, Codable, Equatable, Sendable {
    case prose
    case listItem
    case quote
    case imageNarration
}

/// One word of the narration. `written` is the token as displayed; `spoken` is what is sent to the voice ("" when the
/// token is skipped, e.g. a bare URL). Intro words (title, author) have no location.
public struct ScriptWord: Equatable, Sendable {
    public var written: String
    public var spoken: String
    public var location: WordLocation?
    public var sentence: Int
    public var blockKind: ScriptBlockKind
    var unitID: Int
    var runID: Int?

    public init(
        written: String,
        spoken: String,
        location: WordLocation?,
        sentence: Int,
        blockKind: ScriptBlockKind = .prose
    ) {
        self.written = written
        self.spoken = spoken
        self.location = location
        self.sentence = sentence
        self.blockKind = blockKind
        self.unitID = location?.block ?? -1
        self.runID = nil
    }

    init(
        written: String,
        spoken: String,
        location: WordLocation?,
        sentence: Int,
        blockKind: ScriptBlockKind,
        unitID: Int,
        runID: Int?
    ) {
        self.written = written
        self.spoken = spoken
        self.location = location
        self.sentence = sentence
        self.blockKind = blockKind
        self.unitID = unitID
        self.runID = runID
    }

    public static func == (lhs: ScriptWord, rhs: ScriptWord) -> Bool {
        lhs.written == rhs.written
            && lhs.spoken == rhs.spoken
            && lhs.location == rhs.location
            && lhs.sentence == rhs.sentence
            && lhs.blockKind == rhs.blockKind
    }
}

/// A run of script words narrated by one speech request.
public struct ScriptChunk: Equatable, Sendable {
    public var words: Range<Int>
    /// Exactly the text sent to the speech API.
    public var text: String
    /// sha256(model, voice, text), plus the style cue for providers that get one (`SpeechClient.style(for:)`):
    /// reused while it matches, regenerated when any part changes.
    public var key: String
    public var voiceOverride: String?
    /// True when this chunk consists of blockquote text.
    public var isQuote: Bool
    /// True when this chunk opens a contiguous blockquote run.
    public var entersQuote: Bool
    /// True when this chunk closes a contiguous blockquote run.
    public var exitsQuote: Bool

    public init(
        words: Range<Int>,
        text: String,
        key: String,
        isQuote: Bool = false,
        entersQuote: Bool = false,
        exitsQuote: Bool = false
    ) {
        self.words = words
        self.text = text
        self.key = key
        self.isQuote = isQuote
        self.entersQuote = entersQuote
        self.exitsQuote = exitsQuote
    }
}

/// The narration of one article: the spoken words in order, their sentences, and how they are chunked.
public struct NarrationScript: Equatable, Sendable {
    public var words: [ScriptWord]
    /// Word ranges, in order; `words[i].sentence` indexes this.
    public var sentences: [Range<Int>]
    public var chunks: [ScriptChunk]
    /// First word index of each spoken unit (intro, then each block), preserved so `forLocalFish`
    /// reproduces identical OpenRouter chunk boundaries even when re-chunking from a Gemini script.
    var blockStarts: [Int]

    public init(words: [ScriptWord], sentences: [Range<Int>], chunks: [ScriptChunk]) {
        self.words = words
        self.sentences = sentences
        self.chunks = chunks
        self.blockStarts = []
    }

    init(words: [ScriptWord], sentences: [Range<Int>], chunks: [ScriptChunk], blockStarts: [Int]) {
        self.words = words
        self.sentences = sentences
        self.chunks = chunks
        self.blockStarts = blockStarts
    }

    public static func == (lhs: NarrationScript, rhs: NarrationScript) -> Bool {
        lhs.words == rhs.words && lhs.sentences == rhs.sentences && lhs.chunks == rhs.chunks
    }

    public func chunk(containing word: Int) -> Int {
        chunks.firstIndex { $0.words.contains(word) } ?? max(0, chunks.count - 1)
    }

    // MARK: Limits

    /// The first chunk is cut short so playback starts within a second or two.
    static let firstChunkWords = 14
    static let firstChunkSentences = 2
    /// The first chunk is sized the same for every provider, so larger later limits never slow the start.
    static let firstChunkLimits = ChunkLimits.openRouter

    // MARK: Building

    public static func build(
        item: Item,
        body: String,
        pronunciations: [String: String],
        model: String,
        voice: String,
        imageNarrations: [String: String] = [:]
    ) -> NarrationScript {
        var b = Builder(pronunciations: Pronouncer(pronunciations), imageNarrations: imageNarrations)
        b.intro(item)
        for (i, block) in ArticleBlocks.blocks(for: ArticleBlocks.readerBody(body, item: item), title: item.title).enumerated() { b.block(block, index: i) }
        return finish(builder: &b, model: model, voice: voice)
    }

    /// Builds a narration script for a single book chapter only, matching `ArticleBlocks.blocks(for: body, title: title)`.
    public static func buildChapter(
        title: String,
        body: String,
        pronunciations: [String: String],
        model: String,
        voice: String,
        imageNarrations: [String: String] = [:]
    ) -> NarrationScript {
        var b = Builder(pronunciations: Pronouncer(pronunciations), imageNarrations: imageNarrations)
        b.chapterIntro(title)
        for (i, block) in ArticleBlocks.blocks(for: body, title: title).enumerated() { b.block(block, index: i) }
        return finish(builder: &b, model: model, voice: voice)
    }

    /// Spoken text of the whole script with blank lines between blocks, matching Deepwell reading order.
    public var plainText: String {
        words.isEmpty ? "" : Chunker.text(words, 0..<words.count)
    }

    /// Non-empty paragraphs of `plainText` in reading order.
    public var paragraphs: [String] {
        plainText
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Re-chunks this script using OpenRouter chunk limits for a local Fish Audio narration manifest.
    public func forLocalFish(model: String, voice: String) -> NarrationScript {
        guard !words.isEmpty else {
            return NarrationScript(words: words, sentences: sentences, chunks: [], blockStarts: blockStarts)
        }
        let starts = blockStarts.isEmpty ? Self.inferredBlockStarts(for: words) : blockStarts
        let ranges = Chunker.chunks(script: self, blockStarts: starts, limits: .openRouter)
        let rebuiltChunks = Self.buildChunks(ranges: ranges, words: words, model: model, voice: voice, style: nil)
        return NarrationScript(words: words, sentences: sentences, chunks: rebuiltChunks, blockStarts: starts)
    }

    /// Single-chunk representation matching legacy stitched local Fish Audio manifests written before per-chunk batching.
    public func forLegacySingleChunkLocalFish(model: String, voice: String) -> NarrationScript {
        guard !words.isEmpty else {
            return NarrationScript(words: words, sentences: sentences, chunks: [], blockStarts: blockStarts)
        }
        let range = 0..<words.count
        let text = Chunker.text(words, range)
        let key = Self.digest(model, voice, text)
        return NarrationScript(
            words: words,
            sentences: sentences,
            chunks: [ScriptChunk(words: range, text: text, key: key)],
            blockStarts: blockStarts
        )
    }

    private static func inferredBlockStarts(for words: [ScriptWord]) -> [Int] {
        guard !words.isEmpty else { return [] }
        var starts = [0]
        var lastBlock = words[0].location?.block
        for i in 1..<words.count {
            let block = words[i].location?.block
            if block != lastBlock {
                starts.append(i)
                lastBlock = block
            }
        }
        return starts
    }

    private static func finish(builder b: inout Builder, model: String, voice: String) -> NarrationScript {
        b.endSentence()
        var script = NarrationScript(words: b.words, sentences: b.sentences, chunks: [], blockStarts: b.blockStarts)
        if LocalFishNarration.isLocalModel(model) {
            return script.forLocalFish(model: model, voice: voice)
        }
        let style = SpeechClient.style(for: model)
        let ranges = Chunker.chunks(script: script, blockStarts: b.blockStarts, limits: .forModel(model))
        script.chunks = buildChunks(ranges: ranges, words: script.words, model: model, voice: voice, style: style)
        return script
    }

    private static func buildChunks(
        ranges: [Range<Int>],
        words: [ScriptWord],
        model: String,
        voice: String,
        style: String?
    ) -> [ScriptChunk] {
        let quoteFlags = ranges.map { range in
            !range.isEmpty && words[range].allSatisfy { $0.blockKind == .quote }
        }
        let quoteRuns = ranges.map { range -> Int? in
            guard !range.isEmpty, words[range.lowerBound].blockKind == .quote else { return nil }
            return words[range.lowerBound].runID
        }
        return ranges.enumerated().map { idx, range in
            let text = Chunker.text(words, range)
            let key = style.map { digest(model, voice, text, $0) } ?? digest(model, voice, text)
            let isQuote = quoteFlags[idx]
            let thisRun = quoteRuns[idx]
            let prevSameQuote = idx > 0 && quoteFlags[idx - 1] && quoteRuns[idx - 1] == thisRun
            let nextSameQuote = idx + 1 < ranges.count && quoteFlags[idx + 1] && quoteRuns[idx + 1] == thisRun
            return ScriptChunk(
                words: range,
                text: text,
                key: key,
                isQuote: isQuote,
                entersQuote: isQuote && !prevSameQuote,
                exitsQuote: isQuote && !nextSameQuote
            )
        }
    }

    /// Length-prefixed sha256, like readcast's `_digest`.
    static func digest(_ parts: String...) -> String {
        var h = SHA256()
        for p in parts {
            let d = Data(p.utf8)
            var n = UInt64(d.count).bigEndian
            h.update(data: Data(bytes: &n, count: 8))
            h.update(data: d)
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// How big later chunks may grow. Each speech request is stateless, so fewer, larger chunks mean fewer chances for the
/// voice's pace or tone to jump between them.
struct ChunkLimits: Equatable, Sendable {
    var wordLimit: Int
    var charLimit: Int
    /// Later chunks pack whole blocks up to about this many words.
    var targetWords: Int

    /// readcast's limits: paragraph-sized, without one request per heading.
    static let openRouter = ChunkLimits(wordLimit: 350, charLimit: 1900, targetWords: 120)
    /// Gemini TTS drifts in speed between requests, so it gets about four times fewer of them.
    static let gemini = ChunkLimits(wordLimit: 700, charLimit: 4500, targetWords: 450)

    static func forModel(_ model: String) -> ChunkLimits {
        switch NarrationSettings.provider(for: model) {
        case .openRouter: .openRouter
        case .gemini: .gemini
        }
    }
}

/// Builds words and sentences block by block.
private struct Builder {
    let pronunciations: Pronouncer
    let imageNarrations: [String: String]
    var words: [ScriptWord] = []
    var sentences: [Range<Int>] = []
    /// First word index of each spoken unit (the intro, then each block): chunks prefer to break here.
    var blockStarts: [Int] = []
    private var sentenceStart = 0
    private var nextUnitID = 0
    private var listCounter = 0
    private var listRunID = 0
    private var inQuoteRun = false
    private var quoteRunID = 0

    init(pronunciations: Pronouncer, imageNarrations: [String: String] = [:]) {
        self.pronunciations = pronunciations
        self.imageNarrations = imageNarrations
    }

    private mutating func allocateUnitID() -> Int {
        let id = nextUnitID
        nextUnitID += 1
        return id
    }

    mutating func intro(_ item: Item) {
        var parts = [item.title.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let a = item.author?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty { parts.append("By \(a)") }
        let text = parts.filter { !$0.isEmpty }.map(Self.terminated).joined(separator: " ")
        guard !text.isEmpty else { return }
        blockStarts.append(words.count)
        let unitID = allocateUnitID()
        add(tokens: Self.tokens(text).map { ($0.0, nil) }, blockKind: .prose, unitID: unitID, runID: nil)
        endSentence()
    }

    mutating func chapterIntro(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        blockStarts.append(words.count)
        let unitID = allocateUnitID()
        add(tokens: Self.tokens(Self.terminated(trimmed)).map { ($0.0, nil) }, blockKind: .prose, unitID: unitID, runID: nil)
        endSentence()
    }

    mutating func block(_ block: ArticleBlock, index: Int) {
        let terminate: Bool
        let blockKind: ScriptBlockKind
        var runID: Int? = nil

        switch block {
        case .bullet, .numbered:
            terminate = true
            blockKind = .listItem
            inQuoteRun = false
            if listCounter == 0 { listRunID += 1 }
            listCounter += 1
            runID = listRunID
        case .quote:
            terminate = false
            blockKind = .quote
            listCounter = 0
            if !inQuoteRun {
                quoteRunID += 1
                inQuoteRun = true
            }
            runID = quoteRunID
        case .heading:
            terminate = true
            blockKind = .prose
            listCounter = 0
            inQuoteRun = false
        case .paragraph:
            terminate = false
            blockKind = .prose
            listCounter = 0
            inQuoteRun = false
        case .table(let table):
            listCounter = 0
            inQuoteRun = false
            blockStarts.append(words.count)
            let unitID = allocateUnitID()
            for row in table.rows {
                let text = row.map { String($0.characters) }.filter { !$0.isEmpty }.joined(separator: ", ")
                guard !text.isEmpty else { continue }
                add(tokens: Self.tokens(Self.terminated(text)).map { ($0.0, nil) }, blockKind: .prose, unitID: unitID, runID: nil)
                endSentence()
            }
            return
        case .image(_, let url):
            listCounter = 0
            inQuoteRun = false
            guard let spoken = imageNarrations[url.absoluteString]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !spoken.isEmpty else { return }
            let toks = Self.tokens(Self.terminated(spoken)).map { ($0.0, Optional<WordLocation>.none) }
            guard !toks.isEmpty else { return }
            blockStarts.append(words.count)
            let unitID = allocateUnitID()
            add(tokens: toks, blockKind: .imageNarration, unitID: unitID, runID: nil)
            endSentence()
            return
        case .code, .rule, .caption:
            listCounter = 0
            inQuoteRun = false
            return
        }
        guard let inline = block.inlineMarkdown else { return }
        let plain = ArticleBlocks.plainText(inline)
        let toks = Self.tokens(plain).map { ($0.0, Optional(WordLocation(block: index, range: $0.1))) }
        guard !toks.isEmpty else { return }
        blockStarts.append(words.count)
        let start = words.count
        let unitID = allocateUnitID()
        let firstTokenAlreadyNumbered = blockKind == .listItem
            && (toks.first?.0.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/^\d+[.)]$/#) != nil)
        if blockKind == .listItem && !firstTokenAlreadyNumbered {
            words.append(ScriptWord(
                written: "\(listCounter).",
                spoken: "\(listCounter).",
                location: nil,
                sentence: sentences.count,
                blockKind: .listItem,
                unitID: unitID,
                runID: runID
            ))
        }
        add(tokens: toks, blockKind: blockKind, unitID: unitID, runID: runID)
        if blockKind == .listItem, firstTokenAlreadyNumbered,
           let first = words[start...].firstIndex(where: { !$0.spoken.isEmpty }) {
            words[first].spoken = "\(listCounter)."
        }
        if terminate, let last = words[start...].lastIndex(where: { !$0.spoken.isEmpty }),
           !Self.endsSentence(words[last].spoken) {
            words[last].spoken += "."
        }
        endSentence()
    }

    private mutating func add(tokens: [(String, WordLocation?)], blockKind: ScriptBlockKind, unitID: Int, runID: Int?) {
        let spoken = pronunciations.speak(tokens.map(\.0))
        for (i, t) in tokens.enumerated() {
            words.append(ScriptWord(
                written: t.0,
                spoken: spoken[i],
                location: t.1,
                sentence: sentences.count,
                blockKind: blockKind,
                unitID: unitID,
                runID: runID
            ))
            if Self.endsSentence(t.0), !Self.isAbbreviation(t.0), i < tokens.count - 1 { endSentence() }
        }
    }

    mutating func endSentence() {
        guard words.count > sentenceStart else { return }
        sentences.append(sentenceStart..<words.count)
        sentenceStart = words.count
        // Words added since the last boundary were tagged with the sentence index at the time; that is this one.
    }

    static func terminated(_ s: String) -> String { endsSentence(s) ? s : s + "." }

    static func endsSentence(_ token: String) -> Bool {
        token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]»*_")).last.map { ".!?".contains($0) } ?? false
    }

    static let abbreviations: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "e.g.", "i.e.", "vs.", "etc."]

    /// Titles and initials stay attached to the name after them, as in readcast's sentence splitter.
    static func isAbbreviation(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“‘(["))
        if abbreviations.contains(t.lowercased()) { return true }
        return t.count == 2 && t.first!.isUppercase && t.last == "."
    }

    /// Whitespace-separated tokens with their `Character` ranges.
    static func tokens(_ s: String) -> [(String, Range<Int>)] {
        var out: [(String, Range<Int>)] = []
        var cur = "", start = 0, i = 0
        for c in s {
            if c.isWhitespace {
                if !cur.isEmpty { out.append((cur, start..<i)); cur = "" }
            } else {
                if cur.isEmpty { start = i }
                cur.append(c)
            }
            i += 1
        }
        if !cur.isEmpty { out.append((cur, start..<i)) }
        return out
    }
}

/// Turns written tokens into spoken ones: typography (readcast's `normalise_typography`), dropped URLs, and the
/// pronunciation map (whole words, case-insensitive; multi-word keys match runs of tokens).
struct Pronouncer {
    private let map: [[String]: String]   // folded key words -> spoken
    private let longest: Int

    init(_ entries: [String: String]) {
        var m: [[String]: String] = [:]
        for (k, v) in entries {
            let ws = k.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }
            if !ws.isEmpty, !ws.contains("") { m[ws] = v }
        }
        map = m
        longest = m.keys.map(\.count).max() ?? 0
    }

    static func fold(_ s: String) -> String { core(s).core.lowercased() }

    /// Splits leading and trailing punctuation from the word itself.
    static func core(_ s: String) -> (lead: String, core: String, trail: String) {
        let chars = Array(s)
        var a = 0, b = chars.count
        func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        while a < b, !isWordChar(chars[a]) { a += 1 }
        while b > a, !isWordChar(chars[b - 1]) { b -= 1 }
        return (String(chars[..<a]), String(chars[a..<b]), String(chars[b...]))
    }

    func speak(_ tokens: [String]) -> [String] {
        var out = tokens.map(Self.typography)
        var i = 0
        while i < tokens.count {
            var matched = false
            if longest > 0 {
                for n in stride(from: min(longest, tokens.count - i), through: 1, by: -1) {
                    var key = tokens[i..<(i + n)].map(Self.fold)
                    var suffix = ""
                    if map[key] == nil, let tail = key.last, let s = ["'s", "’s"].first(where: { tail.hasSuffix($0) }) {
                        key[key.count - 1] = String(tail.dropLast(s.count)); suffix = "'s"   // possessive: "beehiiv's"
                    }
                    guard let spoken = map[key] else { continue }
                    let first = Self.core(out[i]), last = Self.core(out[i + n - 1])
                    out[i] = first.lead + spoken + suffix + last.trail
                    for j in (i + 1)..<(i + n) where j < i + n { out[j] = "" }
                    i += n; matched = true; break
                }
            }
            if !matched { i += 1 }
        }
        return out
    }

    static func typography(_ token: String) -> String {
        let lower = token.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") { return "" }
        var s = token
        for (old, new) in [("‘", "'"), ("’", "'"), ("“", "\""), ("”", "\""), ("—", ", "), ("…", "."), ("\u{00a0}", " "),
                           ("[", ""), ("]", "")] {
            s = s.replacingOccurrences(of: old, with: new)
        }
        s = s.replacingOccurrences(of: #"(\d)–(\d)"#, with: "$1 to $2", options: .regularExpression)
        s = s.replacingOccurrences(of: "–", with: ", ")
        s = s.replacingOccurrences(of: "→", with: " then ")
        return s.trimmingCharacters(in: .whitespaces)
    }
}

enum Chunker {
    /// The spoken text of a word range: tokens joined by spaces within a block, single newline between
    /// consecutive items in the same list or contiguous quote run, and a blank line between other blocks.
    static func text(_ words: [ScriptWord], _ range: Range<Int>) -> String {
        var out = ""
        var lastUnitID: Int?
        var lastKind: ScriptBlockKind?
        var lastRunID: Int?
        for w in words[range] where !w.spoken.isEmpty {
            if !out.isEmpty {
                if w.unitID == lastUnitID {
                    out += " "
                } else if (w.blockKind == .listItem || w.blockKind == .quote),
                          w.blockKind == lastKind,
                          let run = w.runID, run == lastRunID {
                    out += "\n"
                } else {
                    out += "\n\n"
                }
            }
            out += w.spoken
            lastUnitID = w.unitID
            lastKind = w.blockKind
            lastRunID = w.runID
        }
        return out
    }

    static func chunks(script: NarrationScript, blockStarts: [Int], limits: ChunkLimits) -> [Range<Int>] {
        let words = script.words
        let later = limits
        func fits(_ words: [ScriptWord], _ r: Range<Int>, _ l: ChunkLimits = later) -> Bool {
            words[r].filter { !$0.spoken.isEmpty }.count <= l.wordLimit && text(words, r).count <= l.charLimit
        }
        guard !words.isEmpty else { return [] }
        var out: [Range<Int>] = []

        // First chunk: whole sentences until it has a dozen-odd words, at most two sentences,
        // without mixing quote and non-quote blocks.
        let firstIsQuote = words[0].blockKind == .quote
        var first = 0
        for (n, s) in script.sentences.enumerated() {
            let sentenceIsQuote = words[s.lowerBound].blockKind == .quote
            if first > 0 && sentenceIsQuote != firstIsQuote { break }
            if !fits(words, 0..<s.upperBound, NarrationScript.firstChunkLimits) { break }
            first = s.upperBound
            if n + 1 >= NarrationScript.firstChunkSentences || first >= NarrationScript.firstChunkWords { break }
        }
        if first == 0 {
            // One giant opening sentence exceeding firstChunkLimits: cut cleanly within word and char limits.
            var end = 1
            while end < words.count && fits(words, 0..<(end + 1), NarrationScript.firstChunkLimits) {
                end += 1
            }
            first = end
        }
        out.append(0..<first)

        // Units after it: the rest of the first chunk's block, then each block.
        var units: [Range<Int>] = []
        var bounds = blockStarts.filter { $0 > first } + [words.count]
        if first < (bounds.first ?? words.count) { units.append(first..<bounds[0]) }
        while bounds.count > 1 { units.append(bounds[0]..<bounds[1]); bounds.removeFirst() }

        func quoteState(_ r: Range<Int>) -> (isQuote: Bool, runID: Int?) {
            guard !r.isEmpty else { return (false, nil) }
            let w = words[r.lowerBound]
            return (w.blockKind == .quote, w.blockKind == .quote ? w.runID : nil)
        }

        var cur: Range<Int>?
        func close() { if let c = cur { out.append(c); cur = nil } }
        for unit in units where !unit.isEmpty {
            let pieces = fits(words, unit) ? [unit] : split(unit, script: script, fits: { fits($0, $1) })
            for p in pieces {
                if let c = cur {
                    let sameQuoteGroup = quoteState(c) == quoteState(p)
                    let joined = c.lowerBound..<p.upperBound
                    let spoken = words[c].filter { !$0.spoken.isEmpty }.count
                    if sameQuoteGroup, spoken < limits.targetWords, fits(words, joined) { cur = joined } else { close(); cur = p }
                } else { cur = p }
            }
            // A block that alone reaches the target is its own chunk.
            if let c = cur, words[c].filter({ !$0.spoken.isEmpty }).count >= limits.targetWords { close() }
        }
        close()
        return out
    }

    /// An oversized block, packed by sentence (a sentence over the limit is cut to fit word and char limits).
    private static func split(_ unit: Range<Int>, script: NarrationScript,
                              fits: ([ScriptWord], Range<Int>) -> Bool) -> [Range<Int>] {
        let words = script.words
        var sentences: [Range<Int>] = script.sentences.compactMap { s in
            let lo = max(s.lowerBound, unit.lowerBound)
            let hi = min(s.upperBound, unit.upperBound)
            return lo < hi ? lo..<hi : nil
        }
        sentences = sentences.flatMap { s -> [Range<Int>] in
            if fits(words, s) { return [s] }
            var slices: [Range<Int>] = []
            var start = s.lowerBound
            while start < s.upperBound {
                var end = start + 1
                while end < s.upperBound && fits(words, start..<(end + 1)) {
                    end += 1
                }
                slices.append(start..<end)
                start = end
            }
            return slices
        }
        var out: [Range<Int>] = []
        var cur: Range<Int>?
        for s in sentences {
            if let c = cur, fits(words, c.lowerBound..<s.upperBound) { cur = c.lowerBound..<s.upperBound }
            else { if let c = cur { out.append(c) }; cur = s }
        }
        if let c = cur { out.append(c) }
        return out
    }
}
