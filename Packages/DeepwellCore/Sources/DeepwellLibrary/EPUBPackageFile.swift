import Foundation

package enum EPUBPackageFile {
    package static func packageDocument(_ zip: ZipArchive, maxBytes: Int? = nil) throws -> (parser: OPFParser, base: String) {
        let container = try zip.read("META-INF/container.xml", maxBytes: maxBytes)
        guard let opfPath = SimpleXML.firstAttribute("full-path", ofElement: "rootfile", in: container) else { throw ZipError.missing("rootfile") }
        let parsed = OPFParser.parse(try zip.read(opfPath, maxBytes: maxBytes))
        return (parsed, (opfPath as NSString).deletingLastPathComponent)
    }

    /// An href from the OPF, nav or NCX (percent-encoded, relative to that file's folder) as a path inside the zip.
    package static func resolve(_ href: String, base: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        // `standardizingPath` leaves ".." alone in a relative path, and zip paths are relative: fold it by hand.
        var parts: [Substring] = []
        for c in (base.isEmpty ? decoded : base + "/" + decoded).split(separator: "/") {
            switch c {
            case ".": continue
            case "..": if parts.isEmpty || parts.last == ".." { parts.append(c) } else { parts.removeLast() }
            default: parts.append(c)
            }
        }
        return parts.joined(separator: "/")
    }
}

private enum SimpleXML {
    final class AttrFinder: NSObject, XMLParserDelegate {
        let attr: String, element: String
        var found: String?
        init(_ a: String, _ e: String) { attr = a; element = e }
        func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            if found == nil, n == element || n.hasSuffix(":" + element), let v = a[attr] { found = v; p.abortParsing() }
        }
    }
    static func firstAttribute(_ attr: String, ofElement el: String, in data: Data) -> String? {
        let f = AttrFinder(attr, el); let p = XMLParser(data: data); p.delegate = f; p.parse(); return f.found
    }
}

package struct EPUBMetadata: Equatable, Sendable {
    package init() {}

    package var creators: [String] = []
    package var identifiers: [String] = []
    package var publisher: String?
    package var description: String?
    package var subjects: [String] = []
}

package final class OPFParser: NSObject, XMLParserDelegate {
    package var manifest: [String: String] = [:]
    package var spine: [String] = []
    /// First `<itemref>` in the spine regardless of `linear="no"` (used for cover fallback).
    package var firstSpineID: String?
    package var title: String?
    package var metadata = EPUBMetadata()
    package var isValid = false
    /// The EPUB 3 nav document (properties="nav") and the NCX, as hrefs relative to the OPF.
    package var navHref: String?, ncxHref: String?
    /// The EPUB 3 cover image (properties="cover-image") as an href relative to the OPF.
    package var coverImageHref: String?
    /// The EPUB 2 cover manifest item ID from `<meta name="cover" content="..."/>`.
    package var coverMetaID: String?
    private var field: Substring?
    private var buffer = ""
    private var inMetadata = false

    static func parse(_ data: Data) -> OPFParser {
        let delegate = OPFParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        delegate.isValid = parser.parse()
        return delegate
    }

    package func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String]) {
        let local = n.split(separator: ":").last
        if local == "item", let id = a["id"], let href = a["href"] {
            manifest[id] = href
            let props = a["properties"]?.split(separator: " ") ?? []
            if props.contains("nav") { navHref = href }
            if coverImageHref == nil, props.contains("cover-image") { coverImageHref = href }
            if a["media-type"] == "application/x-dtbncx+xml" { ncxHref = href }
        } else if local == "itemref", let r = a["idref"] {
            if firstSpineID == nil { firstSpineID = r }
            if a["linear"] != "no" { spine.append(r) }
        } else if local == "metadata" {
            inMetadata = true
        } else if inMetadata, local == "meta", coverMetaID == nil,
                  a["name"]?.caseInsensitiveCompare("cover") == .orderedSame,
                  let content = a["content"]?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty {
            coverMetaID = content
        } else if inMetadata, field == nil, let local,
                  ["title", "identifier", "creator", "description", "publisher", "subject"].contains(local) {
            field = local
            buffer = ""
            if local == "identifier", let scheme = a["opf:scheme"] ?? a["scheme"] { buffer = scheme + ":" }
        }
    }

    package func parser(_ p: XMLParser, foundCharacters s: String) { if field != nil { buffer += s } }

    package func parser(_ p: XMLParser, didEndElement n: String, namespaceURI: String?, qualifiedName: String?) {
        let local = n.split(separator: ":").last
        if local == "metadata" { inMetadata = false }
        guard let field, local == field else { return }
        self.field = nil
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch field {
        case "title": if title == nil { title = text }
        case "identifier": metadata.identifiers.append(text)
        case "creator": metadata.creators.append(text)
        case "description": if metadata.description == nil { metadata.description = text }
        case "publisher": if metadata.publisher == nil { metadata.publisher = text }
        case "subject": metadata.subjects.append(text)
        default: break
        }
    }
}
