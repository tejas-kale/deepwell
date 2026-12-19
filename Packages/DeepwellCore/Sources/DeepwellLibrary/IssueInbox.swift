import Foundation

/// The shared folder where the iOS Share Extension queues PDFs and EPUBs for the app.
public struct IssueInbox: Sendable {
    public typealias Kind = EPUBKind

    public static let extensions: Set<String> = ["pdf", "epub"]

    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    public static func accepts(_ file: URL) -> Bool { extensions.contains(file.pathExtension.lowercased()) }

    /// Copies `file` in (temp name, then rename, so the app never sees a partial file). `name` replaces the file's
    /// base name (e.g. a title the user edited); the extension is kept.
    @discardableResult
    public func enqueue(_ file: URL, name: String? = nil, kind: Kind = .magazine) throws -> URL {
        guard Self.accepts(file) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = name.map(Self.safeName).flatMap { $0.isEmpty ? nil : $0 } ?? file.deletingPathExtension().lastPathComponent
        let fileName = "\(base).\(file.pathExtension.lowercased())"
        let marker = file.pathExtension.lowercased() == "epub" && kind == .book ? ".book" : ""
        let stem = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.lowercased().prefix(8))\(marker)-\(fileName)"
        let tmp = directory.appendingPathComponent(stem + ".tmp")
        let dest = directory.appendingPathComponent(stem)
        defer { try? fm.removeItem(at: tmp) }
        try fm.copyItem(at: file, to: tmp)
        try fm.moveItem(at: tmp, to: dest)
        return dest
    }

    /// Queued files, oldest first.
    public func pending() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter(Self.accepts).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Unmarked EPUBs and PDFs keep the original magazine hand-off.
    public static func kind(of queued: URL) -> Kind {
        guard queued.pathExtension.lowercased() == "epub" else { return .magazine }
        let name = queued.deletingPathExtension().lastPathComponent
        guard let prefix = prefix(in: name), name[prefix].hasSuffix(".book-") else { return .magazine }
        return .book
    }

    /// The name the user shared it under: the queued file's name without the timestamp prefix and extension.
    public static func originalTitle(of queued: URL) -> String {
        let name = queued.deletingPathExtension().lastPathComponent
        guard let prefix = prefix(in: name) else { return name }
        return String(name[prefix.upperBound...])
    }

    private static func prefix(in name: String) -> Range<String.Index>? {
        name.range(of: #"^[0-9]+-[0-9a-f]{8}(?:\.book)?-"#, options: .regularExpression)
    }

    private static func safeName(_ s: String) -> String {
        s.components(separatedBy: CharacterSet(charactersIn: "/\\:\n\r\t")).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
