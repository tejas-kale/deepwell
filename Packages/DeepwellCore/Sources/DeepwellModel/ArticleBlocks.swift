import Foundation

/// One block of an article as the reader shows it. Shared by the reader's renderer and narration, so the words that are
/// spoken are exactly the words on screen.
public enum ArticleBlock: Equatable, Sendable {
    case heading(Int, String, id: String? = nil)
    case paragraph(String, id: String? = nil)
    case bullet(String, indent: Int)
    case numbered(String, String, indent: Int = 0)
    case quote(String)
    case code(String)
    case rule
    case image(alt: String, url: URL)
    case caption(String)
    case table(ArticleTable)

    /// The block's inline Markdown source (`nil` for code, rules, images and tables).
    public var inlineMarkdown: String? {
        switch self {
        case .heading(_, let s, _), .paragraph(let s, _), .bullet(let s, _), .numbered(_, let s, _), .quote(let s), .caption(let s): s
        case .code, .rule, .image, .table: nil
        }
    }
}

public enum ArticleBlocks {
    public static let exampleLabel = "Example"
    public static let badgeMarker = "[](#deepwell-badge)"

    private static let legacyBadgeStopwords: Set<String> = [
        "A", "An", "And", "As", "At", "But", "By", "For", "From", "How", "If", "In",
        "Not", "Of", "On", "Or", "See", "That", "The", "These", "This", "Those", "To",
        "Use", "What", "When", "Where", "While", "Who", "Why", "With",
    ]

    /// Older magazine imports stored each paragraph on one line without blank separators.
    public static func readerBody(_ body: String, item: Item) -> String {
        guard item.type == .magazineArticle else { return body }
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
        if text.contains("\n\n") {
            // Old imports had one blank line per section join and none within sections.
            func index(_ key: String) -> Int? {
                item.extraFrontmatter.first { $0.hasPrefix(key + ":") }
                    .flatMap { Int($0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)) }
            }
            // A wrapped line in just one section can produce the same blank line count.
            let sections = text.components(separatedBy: "\n\n")
            guard let start = index("issue_start"), start >= 0,
                  let end = index("issue_end"), end > start,
                  sections.count - 1 == end - start,
                  sections.allSatisfy({ $0.contains("\n") }) else { return text }
        }
        return text.split(separator: "\n").joined(separator: "\n\n")
    }

    /// Repair, parse and tidy an item body into the blocks the reader renders.
    public static func blocks(for markdown: String, title: String? = nil) -> [ArticleBlock] {
        var blocks = ArticleCleaner.clean(parse(MarkdownRepair.repair(markdown)))
        // The reader renders the title separately, and narration includes it in the intro.
        // EPUB extraction often retains it as an ordinary first paragraph.
        if let title, let first = blocks.first {
            let text: String?
            switch first {
            case .heading(_, let s, _), .paragraph(let s, _): text = s
            default: text = nil
            }
            func normalized(_ s: String) -> String {
                plainText(s).split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            }
            if let text, !normalized(title).isEmpty, normalized(text) == normalized(title) {
                blocks.removeFirst()
            }
        }
        // Older clips flattened inline badge spans to plain text: recover single-word labels before
        // a bold lead-in (e.g. "Solution **Evals:**", "Problem **Why?**") and Example list items.
        for index in blocks.indices {
            switch blocks[index] {
            case .bullet(let text, let indent):
                guard !text.hasPrefix(badgeMarker) else { continue }
                if let promoted = promoteLegacyBadge(in: text) {
                    blocks[index] = .bullet(promoted, indent: indent)
                } else if text.hasPrefix(exampleLabel + " ") {
                    let summary = text.dropFirst(exampleLabel.count + 1)
                    if summary.first?.isUppercase == true {
                        blocks[index] = .bullet("\(badgeMarker)**\(exampleLabel)** \(summary)", indent: indent)
                    }
                }
            case .numbered(let number, let text, let indent):
                guard !text.hasPrefix(badgeMarker) else { continue }
                if let promoted = promoteLegacyBadge(in: text) {
                    blocks[index] = .numbered(number, promoted, indent: indent)
                }
            default:
                break
            }
        }
        return blocks
    }

    /// Older clips flattened `<span class="tag tag-solution">Solution</span> <strong>Title:</strong>` to
    /// `Solution **Title:**`. Restore an explicit badge marker on the single-word label.
    private static func promoteLegacyBadge(in text: String) -> String? {
        guard let match = text.firstMatch(of: #/^([\p{Lu}][\p{L}-]{1,19})\s+(\*\*[\p{Lu}][^*]+(?:[:?!.]\*\*|\*\*[:?!.])(?:\s.*)?)$/#) else {
            return nil
        }
        let label = String(match.1)
        guard !legacyBadgeStopwords.contains(label) else { return nil }
        return "\(badgeMarker)**\(label)** \(match.2)"
    }

    /// The leading inline badge range of a list item. New clips carry an explicit `badgeMarker` from extraction;
    /// older clips fall back to matching a leading `**Example**` run so ordinary bold text is never misclassified.
    public static func listBadgeRange(in rawInline: String, attributed: AttributedString) -> Range<AttributedString.Index>? {
        guard let first = attributed.runs.first,
              first.inlinePresentationIntent?.contains(.stronglyEmphasized) == true,
              first.link == nil else { return nil }
        if rawInline.hasPrefix(badgeMarker) {
            return first.range
        }
        if attributed[first.range].characters.elementsEqual(exampleLabel) {
            return first.range
        }
        return nil
    }

    /// Inline footnote/reference citation runs: numbered fragment links targeting notes (not section headings),
    /// comma separators between consecutive citation links (`1, 2`), and mid-sentence bracketed footnote markers
    /// (`[1]`) produced from `#fn:` links and sidenotes. Leading numbers at the start of a block are ignored.
    public static func citationRanges(
        in attributed: AttributedString,
        noteFragments: Set<String> = [],
        headingFragments: Set<String> = []
    ) -> [Range<AttributedString.Index>] {
        let runs = Array(attributed.runs)
        var isCitationLink = Array(repeating: false, count: runs.count)
        for (i, run) in runs.enumerated() {
            guard run.range.lowerBound > attributed.startIndex,
                  let url = run.link,
                  let fragment = sectionFragment(in: url) ?? (url.fragment?.isEmpty == false ? url.fragment : nil) else {
                continue
            }
            let text = String(attributed[run.range].characters).trimmingCharacters(in: .whitespaces)
            guard text.wholeMatch(of: #/^\[?\d{1,3}\]?$/#) != nil else { continue }
            if headingFragments.contains(fragment) { continue }
            let matchesNoteTarget = noteFragments.contains(fragment)
            let matchesNoteID = fragment.firstMatch(of: #/(?i)^(?:note|fn|footnote|cite(?:_note)?|ref|endnote|ftn|sdfootnote|_ftn|bib)(?:[-_:.\d]|$)/#) != nil
            if matchesNoteTarget || matchesNoteID {
                isCitationLink[i] = true
            }
        }
        var ranges: [Range<AttributedString.Index>] = []
        for (i, run) in runs.enumerated() {
            if isCitationLink[i] {
                ranges.append(run.range)
            } else if run.link == nil {
                let runText = String(attributed[run.range].characters)
                if i > 0, i + 1 < runs.count, isCitationLink[i - 1], isCitationLink[i + 1],
                   runText.trimmingCharacters(in: .whitespaces) == "," {
                    ranges.append(run.range)
                    continue
                }
                for match in runText.matches(of: #/\[\d{1,3}\]/#) {
                    let loOffset = runText.distance(from: runText.startIndex, to: match.range.lowerBound)
                    let hiOffset = runText.distance(from: runText.startIndex, to: match.range.upperBound)
                    let attrLo = attributed.characters.index(run.range.lowerBound, offsetBy: loOffset)
                    let attrHi = attributed.characters.index(run.range.lowerBound, offsetBy: hiOffset)
                    guard attrLo > attributed.startIndex else { continue }
                    let before = attributed.characters[attributed.characters.index(before: attrLo)]
                    if before.isWhitespace || ".!?,;:".contains(before) {
                        ranges.append(attrLo..<attrHi)
                    }
                }
            }
        }
        return ranges
    }

    /// Inline Markdown as the reader parses it (bold, italic, code, links), with whitespace preserved.
    public static func attributed(_ inline: String) -> AttributedString {
        let stripped = inline.hasPrefix(badgeMarker) ? String(inline.dropFirst(badgeMarker.count)) : inline
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: stripped, options: opts)) ?? AttributedString(stripped)
    }

    /// The characters the reader displays for an inline Markdown string. Word ranges in narration count `Character`s of this.
    public static func plainText(_ inline: String) -> String { String(attributed(inline).characters) }

    /// Resolve fragment links against original heading and paragraph IDs. Older clips can resolve
    /// contents links by a unique heading label and `#note-N` citations by a unique number under Notes.
    public static func sectionTargets(in blocks: [ArticleBlock]) -> [String: Int] {
        var targets: [String: Int] = [:]
        var headingsByLabel: [String: [Int]] = [:]
        var notesByNumber: [String: [Int]] = [:]
        var inNotes = false
        for (index, block) in blocks.enumerated() {
            switch block {
            case .heading(_, let text, let id):
                if let id, targets[id] == nil { targets[id] = index }
                let label = sectionLabel(plainText(text))
                headingsByLabel[label, default: []].append(index)
                inNotes = label.caseInsensitiveCompare("Notes") == .orderedSame
            case .paragraph(let text, let id):
                if let id, targets[id] == nil { targets[id] = index }
                if inNotes, let number = text.firstMatch(of: #/^\*\*([0-9]+)\.\*\*\s/#)?.1 {
                    notesByNumber[String(number), default: []].append(index)
                }
            default: break
            }
        }
        for (number, indices) in notesByNumber where indices.count == 1 && targets["note-\(number)"] == nil {
            if case .paragraph(_, nil) = blocks[indices[0]] {
                targets["note-\(number)"] = indices[0]
            }
        }
        for block in blocks {
            guard let link = sectionLink(in: block), targets[link.fragment] == nil,
                  let matches = headingsByLabel[sectionLabel(link.label)], matches.count == 1,
                  case .heading(_, _, nil) = blocks[matches[0]] else { continue }
            targets[link.fragment] = matches[0]
        }
        return targets
    }

    private static func sectionLabel(_ text: String) -> String {
        let label = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return label.last == "." ? String(label.dropLast()) : label
    }

    /// Only a list entirely of fragment links, with at least one link to a heading, hides its markers.
    public static func isContentsList(_ blocks: [ArticleBlock], sectionTargets: [String: Int]) -> Bool {
        guard !sectionTargets.isEmpty else { return false }
        let fragments = blocks.compactMap { sectionLink(in: $0)?.fragment }
        return fragments.count == blocks.count && fragments.contains { sectionTargets[$0] != nil }
    }

    /// A contents entry has one fragment link as its entire list item, possibly with inline formatting.
    public static func sectionLink(in block: ArticleBlock) -> (fragment: String, label: String)? {
        switch block {
        case .bullet, .numbered: break
        default: return nil
        }
        guard let inline = block.inlineMarkdown, inline.hasPrefix("["), inline.contains("](#") else { return nil }
        let text = attributed(inline)
        guard let url = text.runs.first?.link, let fragment = sectionFragment(in: url),
              text.runs.allSatisfy({ $0.link == url }) else { return nil }
        return (fragment, String(text.characters))
    }

    public static func sectionFragment(in url: URL) -> String? {
        let relative = url.relativeString
        guard relative.hasPrefix("#"), relative.count > 1 else { return nil }
        let fragment = String(relative.dropFirst())
        return fragment.removingPercentEncoding ?? fragment
    }

    public static func parse(_ md: String) -> [ArticleBlock] {
        var blocks: [ArticleBlock] = []
        var para: [String] = []
        var code: [String]?
        var codeIndent = 0
        var codeFenceLength = 0
        func flush() {
            guard !para.isEmpty else { return }
            let tableLines = para.prefix { $0.contains("|") }
            if let table = ArticleTable(markdown: tableLines) {
                blocks.append(.table(table))
                para.removeFirst(tableLines.count)
            }
            if !para.isEmpty {
                let text = para.joined(separator: " ")
                // Older captures can put a numbered note and its backlink directly after the reference.
                let note = #/\[(\d+)\]\(#fn:[^)]+\)\s*\[\1\]\(#fnref:[^)]+\)\s+(.+?[.!?])\s*(?=,)/#
                if let (id, body) = anchoredText(text) {
                    blocks.append(.paragraph(body, id: id))
                } else if let match = text.firstMatch(of: note) {
                    var paragraph = text
                    paragraph.replaceSubrange(match.range, with: " [\(match.1)]")
                    blocks.append(.paragraph(paragraph))
                    blocks.append(.paragraph("[\(match.1)] \(match.2.trimmingCharacters(in: .whitespaces))"))
                } else {
                    blocks.append(.paragraph(text.replacing(#/\[(\d+)\]\(#fn:[^)]+\)/#, with: { " [\($0.1)]" })))
                }
            }
            para.removeAll()
        }
        for raw in md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if line.count >= codeFenceLength && line.allSatisfy({ $0 == "`" }) {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                    codeIndent = 0
                    codeFenceLength = 0
                } else {
                    code!.append(stripLeadingIndent(raw, upTo: codeIndent))
                }
                continue
            }
            if line.hasPrefix("```") {
                flush()
                code = []
                codeIndent = raw.prefix { $0 == " " || $0 == "\t" }.count
                codeFenceLength = line.prefix { $0 == "`" }.count
                continue
            }
            if line.isEmpty { flush(); continue }
            if let h = heading(line) { flush(); blocks.append(h); continue }
            if let m = line.firstMatch(of: #/^!\[([^\]]*)\]\(([^)\s]+)[^)]*\)$/#), let u = URL(string: String(m.2)) {
                flush(); blocks.append(.image(alt: String(m.1), url: u)); continue
            }
            if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), line.count >= 3 { flush(); blocks.append(.rule); continue }
            if line.hasPrefix(">") { flush(); blocks.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))); continue }
            if let m = line.firstMatch(of: #/^[-*+]\s+(.*)$/#) {
                flush()
                let indent = raw.prefix { $0 == " " }.count / 2
                blocks.append(.bullet(String(m.1), indent: indent)); continue
            }
            if let m = line.firstMatch(of: #/^(\d+)[.)]\s+(.*)$/#) {
                flush()
                let indent = raw.prefix { $0 == " " }.count / 2
                blocks.append(.numbered("\(m.1).", String(m.2), indent: indent)); continue
            }
            para.append(line)
        }
        if let c = code { blocks.append(.code(c.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    private static func stripLeadingIndent(_ line: String, upTo indent: Int) -> String {
        guard indent > 0 else { return line }
        var removed = 0
        var index = line.startIndex
        while index < line.endIndex, removed < indent, line[index] == " " || line[index] == "\t" {
            index = line.index(after: index)
            removed += 1
        }
        return String(line[index...])
    }

    private static func heading(_ line: String) -> ArticleBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        let text = line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        if let (id, body) = anchoredText(text) { return .heading(hashes, body, id: id) }
        return .heading(hashes, text.replacing(#/^\[§\]\(#[^)]+\)\s*/#, with: ""))
    }

    private static func anchoredText(_ text: String) -> (id: String, body: String)? {
        guard let match = text.wholeMatch(of: #/\[\]\(#([^\s)]+)\) (.+)/#) else { return nil }
        let id = String(match.1)
        return (id.removingPercentEncoding ?? id, String(match.2))
    }
}

public struct ArticleTable: Equatable, Sendable {
    public let columns: [PresentationIntent.TableColumn.Alignment]
    /// The first row contains the table headings.
    public let rows: [[AttributedString]]

    fileprivate init?(markdown: ArraySlice<String>) {
        guard markdown.count >= 2, markdown[markdown.startIndex + 1].contains("-"),
              let parsed = try? AttributedString(markdown: markdown.joined(separator: "\n")),
              let intents = parsed.runs.first?.presentationIntent?.components,
              case .table(let columns) = intents.last?.kind else { return nil }
        self.columns = columns.map(\.alignment)
        let emptyRow = Array(repeating: AttributedString(), count: columns.count)
        var rows = [emptyRow]
        for run in parsed.runs {
            guard let intents = run.presentationIntent?.components, intents.count == 3,
                  case .tableCell(let column) = intents[0].kind else { continue }
            let row: Int
            switch intents[1].kind {
            case .tableHeaderRow: row = 0
            case .tableRow(let index): row = index
            default: continue
            }
            while rows.count <= row { rows.append(emptyRow) }
            var cellText = AttributedString(parsed[run.range])
            cellText.presentationIntent = nil
            rows[row][column].append(cellText)
        }
        self.rows = rows
    }
}

/// Reader-time tidy-up of extracted article Markdown (the file on disk is left untouched):
/// - preserve inferred captions for local magazine photos and explicit credits for web images;
/// - stand-alone page furniture (the phrase list below, "· 19:52 min", "Published … Updated …") and
///   newsletter button links ("[Share](…)", "[Subscribe now](…)") are dropped.
public enum ArticleCleaner {
    /// Stand-alone blocks that are page furniture, not the article. The reader and speech both take
    /// `ArticleBlocks.blocks(for:)`, so a phrase added here never reaches the screen or the spoken audio.
    /// The whole block must match, ignoring case, a trailing full stop and simple emphasis.
    /// A block that is only a link matches on its label.
    private static let boilerplatePhrases = [
        "Listen",
        "Listen to this story",
        "Image",
        "Advertisement",
        "Supported by",
        "Share",
        "Save",
    ]

    public static func clean(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        var out: [ArticleBlock] = []
        var image: URL?
        for block in blocks {
            guard case .paragraph(let raw, let id) = block else {
                image = nil
                if let inline = block.inlineMarkdown, isBoilerplate(inline) { continue }
                if case .image(_, let url) = block { image = url }
                out.append(block)
                continue
            }
            let (text, credit) = splitCredit(raw.trimmingCharacters(in: .whitespaces))
            if let precedingImage = image {
                image = nil
                if text.isEmpty, let credit { out.append(.caption("Photo: \(credit)")); continue }
                let localImage = precedingImage.isFileURL || precedingImage.scheme == nil
                let creditedImage = credit != nil || text.lowercased().hasPrefix("photo by ")
                if id == nil, !text.isEmpty, !isBoilerplate(text),
                   ((localImage || creditedImage) && text.count < 400) || isWebImageCaption(text) {
                    out.append(.caption(credit.map { "\(text) (\($0))" } ?? text)); continue
                }
            }
            if text.isEmpty || isBoilerplate(text) { continue }
            out.append(.paragraph(text, id: id))
        }
        return out
    }

    /// Recognises web image captions immediately following an `.image` block:
    /// - whole paragraph wrapped in italics (`*...*` or `_..._`, under 400 plain-text chars), or
    /// - short plain-text caption (<= 200 plain-text chars) with no terminal punctuation (`.!?`)
    ///   or with spatial/source cues (`left`, `right`, `source`, `credit`, `photo`, `figure`, `chart`,
    ///   `diagram`, `screenshot`, etc.).
    static func isWebImageCaption(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = ArticleBlocks.plainText(trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, plain.count < 400 else { return false }
        if isWrappedInItalics(trimmed) { return true }
        guard plain.count <= 200 else { return false }
        let strippedEnd = plain.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]»").union(.whitespaces))
        if let last = strippedEnd.last, !".!?".contains(last) {
            return true
        }
        return plain.firstMatch(of: #/(?i)\b(?:left|right|top|bottom|above|below|source|credit|photo|figure|chart|diagram|screenshot|pictured)\b|\bfig\./#) != nil
    }

    private static func isWrappedInItalics(_ s: String) -> Bool {
        let singleStar = s.hasPrefix("*") && s.hasSuffix("*") && !s.hasPrefix("**") && !s.hasSuffix("**") && s.count > 2
        let singleUnderscore = s.hasPrefix("_") && s.hasSuffix("_") && !s.hasPrefix("__") && !s.hasSuffix("__") && s.count > 2
        guard singleStar || singleUnderscore else { return false }
        let attr = ArticleBlocks.attributed(s)
        var sawContent = false
        for run in attr.runs {
            let chunk = String(attr[run.range].characters)
            if chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            sawContent = true
            guard run.inlinePresentationIntent?.contains(.emphasized) == true else { return false }
        }
        return sawContent
    }

    /// "Caption.Credit...Jim Wilson/The New York Times" -> ("Caption.", "Jim Wilson/The New York Times").
    static func splitCredit(_ s: String) -> (String, String?) {
        guard let r = s.range(of: "Credit...") else { return (s, nil) }
        let credit = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return (s[..<r.lowerBound].trimmingCharacters(in: .whitespaces), credit.isEmpty ? nil : credit)
    }

    static func isBoilerplate(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if isBoilerplatePhrase(paragraphText(t)) { return true }
        if t.firstMatch(of: #/^·?\s*\d{1,3}(:\d{2})+\s*(min|minutes)?$/#) != nil { return true }   // "· 19:52 min"
        if t.firstMatch(of: #/^Published\b.*\bUpdated\b.*$/#) != nil, t.count < 80 { return true }
        return isButtonLink(t)
    }

    /// The words to compare with `boilerplatePhrases`. Peels a sole link, one layer of emphasis
    /// and a trailing full stop, repeatedly, so "Listen to this story." and "*Listen to this story*."
    /// both compare as "Listen to this story".
    private static func paragraphText(_ t: String) -> String {
        var s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<4 {
            let next = peelFurniture(s)
            if next == s { break }
            s = next
        }
        return s
    }

    private static func peelFurniture(_ s: String) -> String {
        if let m = s.wholeMatch(of: #/\[([^\]]*)\]\([^)]*\)$/#) {
            return String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let m = s.wholeMatch(of: #/\*\*([^*]+)\*\*$/#) ?? s.wholeMatch(of: #/\*([^*]+)\*$/#)
            ?? s.wholeMatch(of: #/__([^_]+)__$/#) ?? s.wholeMatch(of: #/_([^_]+)_$/#) {
            return String(m.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let last = s.last, ".!?".contains(last) {
            return String(s.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func isBoilerplatePhrase(_ t: String) -> Bool {
        boilerplatePhrases.contains { $0.caseInsensitiveCompare(t) == .orderedSame }
    }

    /// A paragraph that is only a newsletter button link: "[Share](...)", "[Subscribe now](...)", etc.
    static func isButtonLink(_ t: String) -> Bool {
        guard let m = t.firstMatch(of: #/^\[([^\]]{1,40})\]\([^)]*\)$/#) else { return false }
        let label = m.1.trimmingCharacters(in: .whitespaces).lowercased()
        let buttons: Set<String> = ["share", "subscribe", "subscribe now", "share this post", "leave a comment",
                                    "comment", "restack", "get the app", "upgrade to paid", "give a gift subscription",
                                    "start writing", "like", "copy link"]
        return buttons.contains(label) || label.hasPrefix("share ") && label.count < 40
    }
}
