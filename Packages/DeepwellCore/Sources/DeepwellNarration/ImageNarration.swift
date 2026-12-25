import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DeepwellModel
import DeepwellLibrary
import DeepwellTagging

/// Vision gate classification for an article image.
public enum ImageCategory: String, Codable, Equatable, Sendable {
    case photoHumanOrAnimal = "photo_human_or_animal"
    case photoOther = "photo_other"
    case chart
    case diagram
    case screenshot
    case decorative
}

/// The local model's classification of an image, which decides whether it should be narrated.
public struct ImageGateResult: Codable, Equatable, Sendable {
    public var hasProminentHumanOrAnimal: Bool
    public var category: ImageCategory
    public var reason: String

    enum CodingKeys: String, CodingKey {
        case hasProminentHumanOrAnimal = "has_prominent_human_or_animal"
        case category
        case reason
    }

    public init(hasProminentHumanOrAnimal: Bool, category: ImageCategory, reason: String) {
        self.hasProminentHumanOrAnimal = hasProminentHumanOrAnimal
        self.category = category
        self.reason = reason
    }

    /// True only for informational visuals (charts, diagrams, screenshots) without prominent humans or animals.
    public var shouldNarrate: Bool {
        !hasProminentHumanOrAnimal && (category == .chart || category == .diagram || category == .screenshot)
    }
}

/// One cached image gate decision and optional spoken explanation stored in `image-narrations.json`.
public struct ImageNarrationEntry: Codable, Equatable, Sendable {
    public var url: String
    public var category: ImageCategory
    public var hasProminentHumanOrAnimal: Bool
    public var shouldNarrate: Bool
    public var reason: String
    public var narration: String?
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case url
        case category
        case hasProminentHumanOrAnimal = "has_prominent_human_or_animal"
        case shouldNarrate = "should_narrate"
        case reason
        case narration
        case createdAt = "created_at"
    }

    public init(
        url: String,
        category: ImageCategory,
        hasProminentHumanOrAnimal: Bool,
        shouldNarrate: Bool,
        reason: String,
        narration: String?,
        createdAt: Date = Date()
    ) {
        self.url = url
        self.category = category
        self.hasProminentHumanOrAnimal = hasProminentHumanOrAnimal
        self.shouldNarrate = shouldNarrate
        self.reason = reason
        self.narration = narration
        self.createdAt = createdAt
    }
}

/// Sidecar cache persisted at `<item>.narration/image-narrations.json` and synced through iCloud so
/// iPhone and iPad playback reuses chart and diagram narrations without running a vision model on mobile.
public struct ImageNarrationSidecar: Codable, Equatable, Sendable {
    public var version: Int
    public var entries: [String: ImageNarrationEntry]

    public init(version: Int = 1, entries: [String: ImageNarrationEntry] = [:]) {
        self.version = version
        self.entries = entries
    }

    /// Map from image URL string to non-empty spoken narration text for images that passed the vision gate.
    public var spokenNarrations: [String: String] {
        var out: [String: String] = [:]
        for (url, entry) in entries {
            guard entry.shouldNarrate,
                  let text = entry.narration?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { continue }
            out[url] = text
        }
        return out
    }

    public static func fileURL(in folder: URL) -> URL {
        folder.appendingPathComponent(LocalNarrationArtefacts.imageNarrationsJSON)
    }

    public static func load(from folder: URL) -> ImageNarrationSidecar? {
        let url = fileURL(in: folder)
        guard let data = try? CoordinatedFile.read(url),
              let decoded = try? JSONDecoder.narration.decode(ImageNarrationSidecar.self, from: data) else {
            return nil
        }
        return decoded
    }

    public func save(to folder: URL, fileManager fm: FileManager = .default) throws {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = Self.fileURL(in: folder)
        let encoded = try JSONEncoder.narration.encode(self)
        try CoordinatedFile.updateData(url) { _ in encoded }
    }
}

/// One image's classification and, for charts, diagrams and screenshots, its spoken description.
public struct ImageDescription: Equatable, Sendable {
    public var gate: ImageGateResult
    public var narration: String?

    public init(gate: ImageGateResult, narration: String?) {
        self.gate = gate
        self.narration = narration
    }
}

/// Classifies an image and describes it when it carries information. Photos and decorative images get no narration.
public protocol ImageDescriber: Sendable {
    func describe(imageData: Data, precedingContext: String, caption: String?) async throws -> ImageDescription
}

/// Why one image could not be classified or described, before or after the local worker was asked.
public enum ImageNarrationError: Error, Equatable, LocalizedError {
    case addressNotAllowed
    case downloadFailed(Int)
    case unreadableImage
    case invalidReply(String)
    case endpointMissing

    public var errorDescription: String? {
        switch self {
        case .addressNotAllowed:
            return "The image address isn't a web address or a file saved with this item."
        case .downloadFailed(let status):
            return "The image couldn't be downloaded (error \(status))."
        case .unreadableImage:
            return "The image format couldn't be read."
        case .invalidReply(let detail):
            return "The local model's description couldn't be used: \(detail)."
        case .endpointMissing:
            return "The local worker can't describe images yet. Update tts-playground and restart the worker."
        }
    }
}

/// Images in one article that could not be classified or described, shown in the audio queue.
public struct ImageNarrationProblem: Equatable, Sendable {
    public var failed: Int
    public var total: Int
    /// Distinct reasons, in article order.
    public var reasons: [String]

    public init(failed: Int, total: Int, reasons: [String]) {
        self.failed = failed
        self.total = total
        self.reasons = reasons
    }

    public var summary: String {
        "\(failed) of \(total) image\(total == 1 ? "" : "s") couldn't be described"
    }

    public var detail: String { reasons.joined(separator: "\n") }
}

/// Spoken descriptions for an article, plus what went wrong with the images that have none.
public struct ImageNarrationOutcome: Equatable, Sendable {
    /// Map from image URL string to spoken text.
    public var narrations: [String: String]
    public var problem: ImageNarrationProblem?

    public init(narrations: [String: String] = [:], problem: ImageNarrationProblem? = nil) {
        self.narrations = narrations
        self.problem = problem
    }
}

/// Classifies and describes an article's images and caches the results in
/// `<item>.narration/image-narrations.json`. Failed images are reported and never cached, so the next run retries them.
public struct ImageNarrationPipeline: Sendable {
    public typealias ImageLoader = @Sendable (URL) async throws -> Data

    private let describer: ImageDescriber
    private let imageLoader: ImageLoader

    public init(
        describer: ImageDescriber,
        imageLoader: @escaping ImageLoader = { try await ImageNarrationPipeline.defaultImageLoader(url: $0) }
    ) {
        self.describer = describer
        self.imageLoader = imageLoader
    }

    /// Describes any uncached images in `blocks` and saves them in `folder`. Throws only `CancellationError`,
    /// after saving the images already described.
    public func prepareNarrations(
        for blocks: [ArticleBlock],
        folder: URL,
        imageBase: URL? = nil,
        now: Date = Date()
    ) async throws -> ImageNarrationOutcome {
        let saved = ImageNarrationSidecar.load(from: folder) ?? ImageNarrationSidecar()
        var sidecar = saved
        var seen: Set<String> = []
        var failures: [String] = []
        var workerUnreachable: LocalWorkerError?
        var cancelled = false
        var lastProse = ""

        scan: for (idx, block) in blocks.enumerated() {
            switch block {
            case .heading(_, let s, _), .paragraph(let s, _), .bullet(let s, _), .numbered(_, let s, _), .quote(let s):
                let plain = ArticleBlocks.plainText(s).trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty { lastProse = plain }
            case .image(_, let url):
                let key = url.absoluteString
                guard seen.insert(key).inserted, sidecar.entries[key] == nil else { continue }

                let caption: String?
                if idx + 1 < blocks.count, case .caption(let cap) = blocks[idx + 1] {
                    caption = ArticleBlocks.plainText(cap).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    caption = nil
                }

                do {
                    try Task.checkCancellation()
                    // Every further image would fail the same way, after its own timeout.
                    if let workerUnreachable { throw workerUnreachable }
                    guard let resolvedURL = Self.validatedImageURL(url, imageBase: imageBase) else {
                        throw ImageNarrationError.addressNotAllowed
                    }
                    let data = try await imageLoader(resolvedURL)
                    let description = try await describer.describe(
                        imageData: data,
                        precedingContext: lastProse,
                        caption: caption
                    )
                    let gate = description.gate
                    let spoken = gate.shouldNarrate
                        ? description.narration?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                    if gate.shouldNarrate, spoken?.isEmpty ?? true {
                        throw ImageNarrationError.invalidReply("it was empty")
                    }
                    sidecar.entries[key] = ImageNarrationEntry(
                        url: key,
                        category: gate.category,
                        hasProminentHumanOrAnimal: gate.hasProminentHumanOrAnimal,
                        shouldNarrate: gate.shouldNarrate,
                        reason: gate.reason,
                        narration: spoken,
                        createdAt: now
                    )
                } catch {
                    // URLSession reports a cancelled task as a URLError, so check the task as well.
                    if error is CancellationError || Task.isCancelled {
                        cancelled = true
                        break scan
                    }
                    if let e = error as? LocalWorkerError, case .unreachable = e { workerUnreachable = e }
                    failures.append(error.localizedDescription)
                }
            default:
                break
            }
        }

        if sidecar != saved {
            do {
                try sidecar.save(to: folder)
            } catch {
                // Audio must match the saved descriptions, or the reader can't line the two up.
                // Skipped photos lose nothing, so only lost descriptions count as failures.
                let unsaved = sidecar.spokenNarrations.count - saved.spokenNarrations.count
                failures += Array(repeating: "The descriptions couldn't be saved: \(error.localizedDescription)", count: unsaved)
                sidecar = saved
            }
        }
        if cancelled { throw CancellationError() }

        var reasons: [String] = []
        for reason in failures where !reasons.contains(reason) { reasons.append(reason) }
        return ImageNarrationOutcome(
            narrations: sidecar.spokenNarrations,
            problem: failures.isEmpty ? nil
                : ImageNarrationProblem(failed: failures.count, total: seen.count, reasons: reasons)
        )
    }

    /// Validates an image URL from untrusted article Markdown:
    /// - allows `http` and `https` URLs;
    /// - for local relative paths or `file:` URLs, requires `imageBase` and verifies that the canonical path
    ///   (after resolving `..` components and symlinks) stays strictly inside `imageBase`.
    public static func validatedImageURL(_ url: URL, imageBase: URL?) -> URL? {
        if let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                return url
            }
            guard scheme == "file" else { return nil }
        }
        guard let imageBase else { return nil }
        let canonicalBase = imageBase.resolvingSymlinksInPath().standardizedFileURL
        let candidate: URL
        if url.isFileURL {
            candidate = url
        } else {
            candidate = URL(fileURLWithPath: url.path, relativeTo: canonicalBase)
        }
        let canonicalCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        let basePath = canonicalBase.path.hasSuffix("/") ? canonicalBase.path : canonicalBase.path + "/"
        guard canonicalCandidate.path.hasPrefix(basePath) else { return nil }
        return canonicalCandidate
    }

    public static func defaultImageLoader(url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ImageNarrationError.downloadFailed(http.statusCode)
        }
        return data
    }
}

/// Describes images with Gemma 4 E2B through the local Fish Audio worker, which runs outside the app's sandbox.
/// Images and article text only ever go to a loopback address.
public struct LocalWorkerImageDescriber: ImageDescriber {
    private let workerURLString: @Sendable () async -> String
    private let transport: HTTPTransport

    public init(
        workerURLString: @escaping @Sendable () async -> String,
        transport: HTTPTransport = LoopbackURLSessionTransport()
    ) {
        self.workerURLString = workerURLString
        self.transport = transport
    }

    public func describe(imageData: Data, precedingContext: String, caption: String?) async throws -> ImageDescription {
        let client = LocalFishWorkerClient(
            baseURL: try LocalFishWorkerClient.parseBaseURL(await workerURLString()),
            transport: transport
        )
        guard let png = Self.workerPNG(imageData) else { throw ImageNarrationError.unreadableImage }
        let reply = try await client.describeImage(png: png, precedingParagraph: precedingContext, caption: caption ?? "")
        return try Self.validated(reply)
    }

    /// Re-encodes any format the system can read (WebP, GIF, HEIC and so on) as a PNG, because the model's image
    /// reader handles only a few. Scales the long side to at most `maxPixels` and flattens transparency onto white.
    static func workerPNG(_ data: Data, maxPixels: Int = 1600) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        let out = NSMutableData()
        guard let flattened = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, flattened, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    /// Checks the model's reply before it is saved or spoken: 2 to 4 plain sentences for informational images.
    static func validated(_ reply: LocalWorkerImageReply) throws -> ImageDescription {
        let gate = ImageGateResult(
            hasProminentHumanOrAnimal: reply.hasProminentHumanOrAnimal,
            category: reply.category,
            reason: reply.reason
        )
        guard gate.shouldNarrate else { return ImageDescription(gate: gate, narration: nil) }

        let text = (reply.narration ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImageNarrationError.invalidReply("it was empty") }
        guard text.count <= 1200 else { throw ImageNarrationError.invalidReply("it was too long") }
        guard !text.contains("```"), !text.contains("\n#"), !text.hasPrefix("#") else {
            throw ImageNarrationError.invalidReply("it contained Markdown")
        }
        let sentences = countSentences(in: text)
        guard (2...4).contains(sentences) else {
            throw ImageNarrationError.invalidReply("it had \(sentences) sentence\(sentences == 1 ? "" : "s") instead of 2 to 4")
        }
        return ImageDescription(gate: gate, narration: text)
    }

    private static func countSentences(in text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sub, _, _, _ in
            if let trimmed = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty { count += 1 }
        }
        return count
    }
}
