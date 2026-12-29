import Foundation
import PDFKit
import DeepwellLibrary
import DeepwellModel

public enum IssueFormat: String, Sendable {
    case pdf, epub
    public init?(pathExtension: String) {
        switch pathExtension.lowercased() { case "pdf": self = .pdf; case "epub": self = .epub; default: return nil }
    }
}

public enum MagazineError: Error, Equatable {
    case unsupportedFile(String), unreadable(String), badModelResponse, noArticles
}

/// Text of an issue split into positional units: PDF pages, or EPUB spine documents.
/// An article's position within its issue is a unit index (0-based).
public struct ExtractedIssue: Equatable, Sendable {
    public var format: IssueFormat
    public var title: String
    public var units: [String]
    var legacyStarts: [Int] = []
    var hasUnlistedSections: Bool { !legacyStarts.isEmpty }
    /// EPUB images the units link to, as paths inside the zip, in first-use order. The units write each as a
    /// Markdown image line pointing at `<imageFolder>/<zip path>`; whoever stores the units copies these there.
    public var images: [String] = []
    public var hasText: Bool { units.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

public enum IssueExtractor {
    /// `imageFolder`: where an EPUB's images will be copied, relative to the item files (`IssueStore.imageLink`);
    /// nil drops them from the text.
    public static func extract(_ url: URL, imageFolder: String? = nil) throws -> ExtractedIssue {
        guard let format = IssueFormat(pathExtension: url.pathExtension) else { throw MagazineError.unsupportedFile(url.lastPathComponent) }
        switch format {
        case .pdf: return try extractPDF(url)
        case .epub: return try extractEPUB(url, imageFolder: imageFolder)
        }
    }

    static func extractPDF(_ url: URL) throws -> ExtractedIssue {
        guard let doc = PDFDocument(url: url) else { throw MagazineError.unreadable(url.lastPathComponent) }
        let units = (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
        let attr = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespaces)
        return ExtractedIssue(format: .pdf, title: (attr?.isEmpty == false ? attr! : fallbackTitle(url)), units: units)
    }

    static func extractEPUB(_ url: URL, imageFolder: String?) throws -> ExtractedIssue {
        let zip = try ZipArchive(url: url)
        let (pkg, texts, images) = try EPUBPackage.load(zip, imageFolder: imageFolder)
        return ExtractedIssue(format: .epub, title: pkg.title ?? fallbackTitle(url), units: texts, legacyStarts: pkg.legacyStarts, images: images)
    }

    /// File name minus extension and the `<issue id>-` prefix that `IssueStore` adds.
    static func fallbackTitle(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        if let r = base.range(of: "^[0-9a-f]{16}-", options: .regularExpression) { return String(base[r.upperBound...]) }
        return base
    }
}

/// One positional unit of an EPUB: a spine document, or the part of one that starts at a contents or article heading anchor.
public struct EPUBUnit: Hashable, Sendable {
    /// The spine document, as a path inside the zip.
    public var path: String
    /// The anchor (element id) this unit starts at; nil: the start of the document.
    public var fragment: String?
    public init(path: String, fragment: String? = nil) { self.path = path; self.fragment = fragment }
}

/// EPUB container -> OPF -> manifest/spine, as paths inside the zip.
///
/// Magazine positions count spine documents split at contents anchors and StartOfArticle headings.
/// Books use only the table of contents. See IssuePosition for positions saved before the extra cuts.
public struct EPUBPackage: Equatable, Sendable {
    public var title: String?
    public var spinePaths: [String]
    public var units: [EPUBUnit]
    var legacyStarts: [Int] = []

    var metadata: EPUBMetadata = EPUBMetadata()
    var chapterTitles: [String?] = []
    var frontMatter: [Bool] = []
    /// Path inside the zip for the book's cover image, if found.
    var coverImagePath: String?

    public static func parse(_ zip: ZipArchive) throws -> EPUBPackage { try load(zip).package }

    /// The original issue reader uses the same article boundaries as re-import.
    public static func openingUnit(for saved: ItemDocument, in zip: ZipArchive) throws -> EPUBUnit {
        let (package, texts, _) = try load(zip)
        let range = try IssuePosition.resolve(saved, units: texts, legacyStarts: package.legacyStarts)
        return package.units[range.lowerBound]
    }

    /// The package and the plain text of each unit (`texts[i]` belongs to `units[i]`). With an `imageFolder`, each
    /// `<img>` found in the zip becomes `![alt](<imageFolder>/<zip path>)` and its zip path is listed in `images`.
    static func load(_ zip: ZipArchive, imageFolder: String? = nil, forBook: Bool = false) throws -> (package: EPUBPackage, texts: [String], images: [String]) {
        let (parsed, base) = try EPUBPackageFile.packageDocument(zip)
        if forBook {
            guard parsed.isValid, !parsed.spine.isEmpty,
                  parsed.spine.allSatisfy({ parsed.manifest[$0] != nil }) else {
                throw ZipError.corrupt("package manifest or spine")
            }
        }
        let paths = parsed.spine.compactMap { parsed.manifest[$0] }.map { EPUBPackageFile.resolve($0, base: base) }

        // Table-of-contents anchors per spine document, in table-of-contents order.
        var anchors: [String: [String]] = [:]
        let toc = tocTargets(zip, parsed: parsed, base: base)
        var titles: [EPUBUnit: String] = [:]
        for target in toc {
            let unit = EPUBUnit(path: target.path, fragment: target.fragment)
            if let title = target.title, !title.isEmpty, titles[unit] == nil { titles[unit] = title }
            guard let f = target.fragment, !f.isEmpty else { continue }
            if anchors[target.path]?.contains(f) != true { anchors[target.path, default: []].append(f) }
        }

        var legacyStarts: [Int] = []
        var units: [EPUBUnit] = [], texts: [String] = [], images: [String] = []
        var chapterTitles: [String?] = [], frontMatter: [Bool] = []
        let coverSpinePath = parsed.firstSpineID
            .flatMap { parsed.manifest[$0] }
            .map { EPUBPackageFile.resolve($0, base: base) }
            ?? paths.first
        var firstSpineImage: String?
        if let coverSpinePath, !paths.contains(coverSpinePath),
           let coverHTML = (try? zip.read(coverSpinePath)).map({ String(decoding: $0, as: UTF8.self) }) {
            let docBase = (coverSpinePath as NSString).deletingLastPathComponent
            firstSpineImage = Self.firstImagePath(in: coverHTML, docBase: docBase, zip: zip)
        }
        for path in paths {
            let html: String
            if forBook {
                guard let text = String(data: try zip.read(path), encoding: .utf8),
                      text.range(of: #"<(?:html|body)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else {
                    throw ZipError.corrupt(path)
                }
                html = text
            } else {
                html = (try? zip.read(path)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            let docBase = (path as NSString).deletingLastPathComponent
            if path == coverSpinePath, firstSpineImage == nil {
                firstSpineImage = Self.firstImagePath(in: html, docBase: docBase, zip: zip)
            }
            let link: ((String) -> String?)? = imageFolder.map { folder in
                { src in
                    guard !src.contains(":") else { return nil }   // data: or remote: nothing in the zip to copy
                    let file = String(src.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0])
                    let zipPath = EPUBPackageFile.resolve(file, base: docBase)
                    // Never a path that would land outside the image folder once copied.
                    guard zip.contains(zipPath), !zipPath.hasPrefix("/"), !zipPath.split(separator: "/").contains("..") else { return nil }
                    if !images.contains(zipPath) { images.append(zipPath) }
                    return folder + "/" + IssueStore.encodePath(zipPath)
                }
            }
            let listed = anchors[path] ?? []
            var fragments = listed
            let listedAnchors = Set(listed)
            if !forBook {
                var seen = listedAnchors
                for anchor in EPUBSections.articleAnchors(html) where seen.insert(anchor).inserted {
                    fragments.append(anchor)
                }
            }
            let parts = EPUBSections.split(html, at: fragments)
            // A legacy unit begins at the document start or a contents anchor. Extra headings
            // inside that unit must not advance the old position counter.
            for (offset, part) in parts.enumerated() {
                if !forBook && (offset == 0 || part.fragment.map(listedAnchors.contains) == true) {
                    legacyStarts.append(units.count)
                }
                let unit = EPUBUnit(path: path, fragment: part.fragment)
                units.append(unit)
                if forBook {
                    let role = EPUBSections.frontMatterTitle(part.html)
                    chapterTitles.append(titles[unit] ?? EPUBSections.heading(part.html) ?? role)
                    frontMatter.append(role != nil)
                }
                texts.append(HTMLText.plain(part.html, imageLink: link))
            }
        }
        let coverImagePath = Self.resolveCoverPath(parsed: parsed, base: base, firstSpineImage: firstSpineImage, zip: zip)
        let package = EPUBPackage(title: parsed.title, spinePaths: paths, units: units,
                                  legacyStarts: legacyStarts.count == units.count ? [] : legacyStarts,
                                  metadata: parsed.metadata, chapterTitles: chapterTitles, frontMatter: frontMatter,
                                  coverImagePath: coverImagePath)
        return (package, texts, images)
    }

    private static func validZipPath(_ path: String, in zip: ZipArchive) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
              zip.contains(path) else { return nil }
        return path
    }

    private static func resolveCoverPath(parsed: OPFParser, base: String, firstSpineImage: String?, zip: ZipArchive) -> String? {
        if let href = parsed.coverImageHref,
           let resolved = validZipPath(EPUBPackageFile.resolve(href, base: base), in: zip) {
            return resolved
        }
        if let id = parsed.coverMetaID, let href = parsed.manifest[id],
           let resolved = validZipPath(EPUBPackageFile.resolve(href, base: base), in: zip) {
            return resolved
        }
        if let firstSpineImage, let resolved = validZipPath(firstSpineImage, in: zip) {
            return resolved
        }
        return nil
    }

    /// First local image referenced by `<img src="...">` or `<image (xlink:)?href="...">` in a spine document.
    private static func firstImagePath(in html: String, docBase: String, zip: ZipArchive) -> String? {
        let pattern = #"<(?:img\b[^>]*?\ssrc|image\b[^>]*?\s(?:xlink:)?href)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        for match in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard range.location != NSNotFound else { continue }
            let raw = EPUBSections.decodeAttribute(ns.substring(with: range))
            guard !raw.contains(":") else { continue }
            let file = String(raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0])
            let resolved = EPUBPackageFile.resolve(file, base: docBase)
            if let valid = validZipPath(resolved, in: zip) { return valid }
        }
        return nil
    }

    /// Where the table of contents points, in its order: the nav document's `toc` list, else the NCX `navMap`.
    static func tocTargets(_ zip: ZipArchive, parsed: OPFParser, base: String)
        -> [(path: String, fragment: String?, title: String?)] {
        func targets(_ links: [EPUBTOCLink], tocPath: String) -> [(path: String, fragment: String?, title: String?)] {
            let tocBase = (tocPath as NSString).deletingLastPathComponent
            return links.compactMap { link in
                let parts = link.href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard let file = parts.first, !file.isEmpty else { return nil }   // "#x": inside the TOC file itself
                let fragment = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : nil
                return (EPUBPackageFile.resolve(file, base: tocBase), fragment, link.title)
            }
        }
        if let href = parsed.navHref {
            let path = EPUBPackageFile.resolve(href, base: base)
            if let d = try? zip.read(path) {
                let found = targets(EPUBSections.navTocLinks(String(decoding: d, as: UTF8.self)), tocPath: path)
                if !found.isEmpty { return found }
            }
        }
        if let href = parsed.ncxHref {
            let path = EPUBPackageFile.resolve(href, base: base)
            if let d = try? zip.read(path) { return targets(NCXParser.parse(d), tocPath: path) }
        }
        return []
    }
}

struct EPUBTOCLink {
    let href: String
    let title: String?
}

/// Cuts a spine document at table-of-contents anchors.
enum EPUBSections {
    private static let blockOpen = try! NSRegularExpression(
        pattern: "<(?:h[1-6]|p|div|section|article|header|aside|figure|blockquote|ul|ol|li|table)\\b", options: [.caseInsensitive])

    // The Blizzard marks sections such as crossword answers even when the contents omit them.
    // Use the heading anchor so a listed section and its publisher marker share one cut.
    private static let articleHeading = try! NSRegularExpression(
        pattern: #"<div\b[^>]*\sclass\s*=\s*["']StartOfArticle["'][^>]*>\s*<(?:h[1-6]|p)\b[^>]*>\s*<a\b[^>]*\sid\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive])

    static func articleAnchors(_ html: String) -> [String] {
        let ns = html as NSString
        return articleHeading.matches(in: html, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1))
        }
    }

    /// The document as parts: the text before the first anchor (fragment nil; left out when it has no text), then
    /// one part per anchor found, in document order. A part starts at the block element holding its anchor, so a
    /// heading wrapped around `<a id="...">` stays with its article. No anchors found: the whole document, once.
    static func split(_ html: String, at fragments: [String]) -> [(fragment: String?, html: String)] {
        let ns = html as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let blocks = fragments.isEmpty ? [] : blockOpen.matches(in: html, range: whole).map(\.range.location)
        var cuts: [(at: Int, fragment: String)] = []
        for f in fragments {
            let pattern = "\\s(?:id|name)\\s*=\\s*[\"']" + NSRegularExpression.escapedPattern(for: f) + "[\"']"
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: html, range: whole) else { continue }
            let at = blocks.last { $0 <= m.range.location } ?? m.range.location
            if !cuts.contains(where: { $0.at == at }) { cuts.append((at, f)) }
        }
        guard !cuts.isEmpty else { return [(nil, html)] }
        cuts.sort { $0.at < $1.at }
        var out: [(fragment: String?, html: String)] = []
        let lead = ns.substring(to: cuts[0].at)
        if !HTMLText.plain(lead).isEmpty { out.append((nil, lead)) }
        for (i, c) in cuts.enumerated() {
            let end = i + 1 < cuts.count ? cuts[i + 1].at : ns.length
            out.append((c.fragment, ns.substring(with: NSRange(location: c.at, length: end - c.at))))
        }
        return out
    }

    /// The links of the nav document's table of contents (`<nav epub:type="toc">`; not the page list or landmarks),
    /// in order. Read with regexes: nav documents are XHTML and may carry entities `XMLParser` rejects.
    static func navTocLinks(_ html: String) -> [EPUBTOCLink] {
        let ns = html as NSString
        guard let nav = try? NSRegularExpression(pattern: "<nav\\b([^>]*)>([\\s\\S]*?)</nav\\s*>", options: [.caseInsensitive]),
              let type = try? NSRegularExpression(pattern: "epub:type\\s*=\\s*[\"'][^\"']*\\btoc\\b", options: [.caseInsensitive]),
              let link = try? NSRegularExpression(
                pattern: #"<a\b[^>]*?\shref\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</a\s*>"#,
                options: [.caseInsensitive]) else { return [] }
        let navs = nav.matches(in: html, range: NSRange(location: 0, length: ns.length))
        let toc = navs.first { type.firstMatch(in: html, range: $0.range(at: 1)) != nil } ?? (navs.count == 1 ? navs[0] : nil)
        guard let toc else { return [] }
        return link.matches(in: html, range: toc.range(at: 2)).map {
            EPUBTOCLink(href: decodeAttribute(ns.substring(with: $0.range(at: 1))),
                        title: HTMLText.plain(ns.substring(with: $0.range(at: 2))))
        }
    }

    static func heading(_ html: String) -> String? {
        guard let match = html.firstMatch(of: #/<h[1-6]\b[^>]*>([\s\S]*?)<\/h[1-6]\s*>/#.ignoresCase()) else { return nil }
        let title = HTMLText.plain(String(match.1))
        return title.isEmpty ? nil : title
    }

    static func frontMatterTitle(_ html: String) -> String? {
        for match in html.matches(of: #/\bepub:type\s*=\s*["']([^"']+)["']/#.ignoresCase()) {
            for type in match.1.lowercased().split(whereSeparator: \.isWhitespace) {
                switch type {
                case "cover": return "Cover"
                case "titlepage": return "Title Page"
                case "copyright-page", "copyright": return "Copyright"
                case "toc": return "Contents"
                default: continue
                }
            }
        }
        return nil
    }

    static func decodeAttribute(_ s: String) -> String { s.replacingOccurrences(of: "&amp;", with: "&") }
}

/// NCX (EPUB 2 table of contents): links and labels in the navMap.
final class NCXParser: NSObject, XMLParserDelegate {
    private var links: [EPUBTOCLink] = []
    private var points: [String] = []
    private var inNavMap = false
    private var inLabel = false

    static func parse(_ data: Data) -> [EPUBTOCLink] {
        let delegate = NCXParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.links
    }

    func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String]) {
        switch n.split(separator: ":").last {
        case "navMap": inNavMap = true
        case "navPoint" where inNavMap: points.append("")
        case "navLabel" where !points.isEmpty: inLabel = true
        case "content" where inNavMap:
            if let src = a["src"] {
                links.append(EPUBTOCLink(href: src, title: points.last?.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        default: break
        }
    }

    func parser(_ p: XMLParser, foundCharacters s: String) {
        if inLabel, !points.isEmpty { points[points.count - 1] += s }
    }

    func parser(_ p: XMLParser, didEndElement n: String, namespaceURI: String?, qualifiedName: String?) {
        switch n.split(separator: ":").last {
        case "navMap": inNavMap = false
        case "navPoint" where !points.isEmpty: points.removeLast()
        case "navLabel": inLabel = false
        default: break
        }
    }
}

/// Crude HTML-to-text for EPUB chapters (no layout). Block elements become paragraphs separated by a blank line,
/// which is what the reader's Markdown needs to keep them apart; `<br>` is a line break inside a paragraph.
enum HTMLText {
    private static let numericEntity = try! NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);", options: [.caseInsensitive])
    /// `&amp;` is decoded last, so "&amp;lt;" stays "&lt;".
    private static let namedEntities: [(String, String)] = [
        ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", " "),
        ("&mdash;", "\u{2014}"), ("&ndash;", "\u{2013}"), ("&lsquo;", "\u{2018}"), ("&rsquo;", "\u{2019}"),
        ("&ldquo;", "\u{201C}"), ("&rdquo;", "\u{201D}"), ("&hellip;", "\u{2026}"), ("&amp;", "&"),
    ]

    private static let imgTag = try! NSRegularExpression(pattern: "<img\\b[^>]*>", options: [.caseInsensitive])

    /// `imageLink` maps an `<img>`'s `src` to the link of a Markdown image line (its own paragraph); nil, or nil
    /// returned: the image is dropped.
    static func plain(_ html: String, imageLink: ((String) -> String?)? = nil) -> String {
        var s = html
        for pat in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<head[\\s\\S]*?</head>"] {
            s = s.replacingOccurrences(of: pat, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "\n", with: " ")   // source line breaks are not text breaks
        if let imageLink { s = markImages(s, imageLink) }
        s = s.replacingOccurrences(of: "</(p|div|h[1-6]|li|tr|section|article|blockquote|figcaption)\\s*>", with: "\n\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = decodeNumericEntities(s)
        for (k, v) in namedEntities { s = s.replacingOccurrences(of: k, with: v) }
        // Collapse whitespace inside lines; keep one blank line between paragraphs.
        var out: [String] = [], pendingBreak = false
        for raw in s.components(separatedBy: "\n") {
            let line = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if line.isEmpty { pendingBreak = !out.isEmpty; continue }
            if pendingBreak { out.append(""); pendingBreak = false }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// Each `<img>` with a linkable `src` -> a paragraph `![alt](link)`. The alt is decoded and flattened here (no
    /// newlines or brackets) so the line stays one Markdown image; the link is percent-encoded, so later entity
    /// decoding leaves it alone.
    private static func markImages(_ s: String, _ imageLink: (String) -> String?) -> String {
        let ns = NSMutableString(string: s)
        for m in imgTag.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let tag = ns.substring(with: m.range)
            guard let src = attribute("src", in: tag), let link = imageLink(src) else { continue }
            var alt = decodeNumericEntities(attribute("alt", in: tag) ?? "")
            for (k, v) in namedEntities { alt = alt.replacingOccurrences(of: k, with: v) }
            alt = alt.replacingOccurrences(of: "[\\[\\]]", with: "", options: .regularExpression)
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            ns.replaceCharacters(in: m.range, with: "</p>![\(alt)](\(link))</p>")
        }
        return ns as String
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let m = tag.firstMatch(of: try! Regex("\\s\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')").ignoresCase()) else { return nil }
        let v = (m.output[1].substring ?? m.output[2].substring).map(String.init)
        return v.map(EPUBSections.decodeAttribute)
    }

    /// "&#160;" and "&#xA0;" forms; an invalid code point is left as written.
    static func decodeNumericEntities(_ s: String) -> String {
        let ns = NSMutableString(string: s)
        let matches = numericEntity.matches(in: s, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            let hex = m.range(at: 1).length > 0
            guard let code = UInt32(ns.substring(with: m.range(at: 2)), radix: hex ? 16 : 10), let u = Unicode.Scalar(code) else { continue }
            ns.replaceCharacters(in: m.range, with: String(Character(u)))
        }
        return ns as String
    }
}
