import Foundation
import DeepwellTagging

/// Health status reported by the local Fish Audio worker (`GET /health`).
public struct LocalWorkerHealth: Codable, Equatable, Sendable {
    public var status: String
    public var ready: Bool
    public var modelID: String?
    public var mlxAudioAvailable: Bool
    public var ffmpegAvailable: Bool
    public var referenceClipReady: Bool
    public var busy: Bool
    public var activeJobID: String?

    enum CodingKeys: String, CodingKey {
        case status
        case ready
        case modelID = "model_id"
        case fishModelID = "fish_model_id"
        case mlxAudioAvailable = "mlx_audio_available"
        case ffmpegAvailable = "ffmpeg_available"
        case referenceClipReady = "reference_clip_ready"
        case referenceClip = "reference_clip"
        case busy
        case jobRunning = "job_running"
        case activeJobID = "active_job_id"
    }

    private struct ReferenceClipStatus: Decodable {
        var ready: Bool?
    }

    public init(
        status: String = "ok",
        ready: Bool = true,
        modelID: String? = nil,
        mlxAudioAvailable: Bool = true,
        ffmpegAvailable: Bool = true,
        referenceClipReady: Bool = true,
        busy: Bool = false,
        activeJobID: String? = nil
    ) {
        self.status = status
        self.ready = ready
        self.modelID = modelID
        self.mlxAudioAvailable = mlxAudioAvailable
        self.ffmpegAvailable = ffmpegAvailable
        self.referenceClipReady = referenceClipReady
        self.busy = busy
        self.activeJobID = activeJobID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "ok"
        ready = try c.decodeIfPresent(Bool.self, forKey: .ready) ?? (status == "ok")
        modelID = try c.decodeIfPresent(String.self, forKey: .fishModelID)
            ?? (try c.decodeIfPresent(String.self, forKey: .modelID))
        mlxAudioAvailable = try c.decodeIfPresent(Bool.self, forKey: .mlxAudioAvailable) ?? false
        ffmpegAvailable = try c.decodeIfPresent(Bool.self, forKey: .ffmpegAvailable) ?? false
        let nestedRef = try c.decodeIfPresent(ReferenceClipStatus.self, forKey: .referenceClip)
        referenceClipReady = try c.decodeIfPresent(Bool.self, forKey: .referenceClipReady)
            ?? nestedRef?.ready
            ?? false
        busy = try c.decodeIfPresent(Bool.self, forKey: .jobRunning)
            ?? (try c.decodeIfPresent(Bool.self, forKey: .busy))
            ?? false
        activeJobID = try c.decodeIfPresent(String.self, forKey: .activeJobID)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(ready, forKey: .ready)
        try c.encodeIfPresent(modelID, forKey: .fishModelID)
        try c.encode(mlxAudioAvailable, forKey: .mlxAudioAvailable)
        try c.encode(ffmpegAvailable, forKey: .ffmpegAvailable)
        try c.encode(referenceClipReady, forKey: .referenceClipReady)
        try c.encode(busy, forKey: .jobRunning)
        try c.encodeIfPresent(activeJobID, forKey: .activeJobID)
    }
}

/// Job status snapshot reported by `GET /jobs/{job_id}` from the synthesis-only worker.
public struct LocalWorkerJobStatus: Codable, Equatable, Sendable {
    public var jobID: String
    public var status: String
    public var completedParagraphs: Int
    public var totalParagraphs: Int
    public var error: String?
    public var audioURL: String?
    public var audioFormat: String?
    public var fishSettings: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case status
        case state
        case completedParagraphs = "completed_paragraphs"
        case totalParagraphs = "total_paragraphs"
        case error
        case audio
        case audioURL = "audio_url"
        case audioFormat = "audio_format"
        case fishSettings = "fish_settings"
    }

    private struct AudioInfo: Decodable {
        var downloadURL: String?
        var codec: String?

        enum CodingKeys: String, CodingKey {
            case downloadURL = "download_url"
            case codec
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decodeIfPresent(String.self, forKey: .jobID) ?? ""
        if let state = try c.decodeIfPresent(String.self, forKey: .state) {
            status = state
        } else {
            status = try c.decode(String.self, forKey: .status)
        }
        completedParagraphs = try c.decodeIfPresent(Int.self, forKey: .completedParagraphs) ?? 0
        totalParagraphs = try c.decodeIfPresent(Int.self, forKey: .totalParagraphs) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error)
        let audio = try c.decodeIfPresent(AudioInfo.self, forKey: .audio)
        audioURL = try c.decodeIfPresent(String.self, forKey: .audioURL) ?? audio?.downloadURL
        audioFormat = try c.decodeIfPresent(String.self, forKey: .audioFormat) ?? audio?.codec
        fishSettings = try c.decodeIfPresent([String: JSONValue].self, forKey: .fishSettings) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(jobID, forKey: .jobID)
        try c.encode(status, forKey: .state)
        try c.encode(completedParagraphs, forKey: .completedParagraphs)
        try c.encode(totalParagraphs, forKey: .totalParagraphs)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(audioURL, forKey: .audioURL)
        try c.encodeIfPresent(audioFormat, forKey: .audioFormat)
        try c.encode(fishSettings, forKey: .fishSettings)
    }
}

/// Reply from `POST /images/describe`.
struct LocalWorkerImageReply: Decodable {
    var category: ImageCategory
    var hasProminentHumanOrAnimal: Bool
    var reason: String
    var narration: String?

    enum CodingKeys: String, CodingKey {
        case category
        case hasProminentHumanOrAnimal = "has_prominent_human_or_animal"
        case reason
        case narration
    }
}

/// Errors returned when talking to the local Fish Audio HTTP worker.
public enum LocalWorkerError: Error, Equatable, LocalizedError {
    case invalidURL(String)
    case nonLoopbackURL(String)
    case unreachable(URL)
    case http(Int, String)
    case jobFailed(String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid local worker URL: \(raw). Check Settings → Listen."
        case .nonLoopbackURL(let raw):
            return "Local worker URL must use localhost or 127.0.0.1 (got \(raw)). Check Settings → Listen."
        case .unreachable(let url):
            return "Cannot reach the local Fish Audio worker at \(url.absoluteString). Check that the LaunchAgent is running and the URL in Settings is right."
        case .http(let status, let detail):
            return detail.isEmpty ? "Local worker error \(status)." : "Local worker error \(status): \(detail)"
        case .jobFailed(let detail):
            return detail.isEmpty ? "Local worker failed to generate audio." : detail
        case .badResponse(let detail):
            return "Unexpected reply from local worker: \(detail)"
        }
    }
}

/// HTTPTransport that refuses HTTP redirects to non-loopback hosts, keeping article text and downloads strictly local.
public final class LoopbackURLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    public override init() { super.init() }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, LocalFishWorkerClient.isLoopbackURL(url) else {
            throw LocalWorkerError.nonLoopbackURL(request.url?.absoluteString ?? "")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LocalWorkerError.badResponse("non-HTTP response")
        }
        return (data, http)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, LocalFishWorkerClient.isLoopbackURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

/// HTTP client for the isolated Fish Audio Drama 3 localhost worker (`tts-playground`).
public struct LocalFishWorkerClient: Sendable {
    public let baseURL: URL
    public let transport: HTTPTransport

    public init(baseURL: URL, transport: HTTPTransport = LoopbackURLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    /// True only for loopback hosts (`localhost`, `127.0.0.1`, `::1`).
    public static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]"
    }

    public static func isLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host else { return false }
        return isLoopbackHost(host)
    }

    public static func parseBaseURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            throw LocalWorkerError.invalidURL(raw)
        }
        guard isLoopbackHost(host) else {
            throw LocalWorkerError.nonLoopbackURL(raw)
        }
        return url
    }

    public func health() async throws -> LocalWorkerHealth {
        let url = endpoint("health")
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.httpMethod = "GET"
        let (data, resp) = try await send(req)
        try ensureOK(resp, data: data)
        do {
            return try JSONDecoder().decode(LocalWorkerHealth.self, from: data)
        } catch {
            throw LocalWorkerError.badResponse("invalid health JSON")
        }
    }

    func speakers(_ passages: [QuotePassage]) async throws -> [String: QuoteSpeakers.Speaker] {
        var request = URLRequest(url: endpoint("quotes/speakers"), timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["passages": passages])
        let (data, response) = try await send(request)
        try ensureOK(response, data: data)
        return try JSONDecoder().decode([String: QuoteSpeakers.Speaker].self, from: data)
    }

    public func submitJob(itemID: String, title: String, text: String, paragraphs: [String], voice: String? = nil) async throws -> String {
        let url = endpoint("jobs")
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = [
            "item_id": itemID,
            "title": title,
            "text": text,
            "paragraphs": paragraphs,
        ]
        payload["voice"] = voice
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await send(req)
        try ensureOK(resp, data: data)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let jobID = json["job_id"] as? String, !jobID.isEmpty else {
            throw LocalWorkerError.badResponse("missing job_id in submit response")
        }
        return jobID
    }

    public func jobStatus(jobID: String) async throws -> LocalWorkerJobStatus {
        let encoded = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobID
        let url = endpoint("jobs/\(encoded)")
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "GET"
        let (data, resp) = try await send(req)
        try ensureOK(resp, data: data)
        do {
            return try JSONDecoder().decode(LocalWorkerJobStatus.self, from: data)
        } catch {
            throw LocalWorkerError.badResponse("invalid job status JSON")
        }
    }

    public func downloadAudio(jobID: String, audioURL: String?, fallbackFormat: String?) async throws -> (data: Data, fileExtension: String) {
        let encoded = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobID
        let url = try resolve(pathOrURL: audioURL) ?? endpoint("jobs/\(encoded)/audio")
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "GET"
        let (data, resp) = try await send(req)
        try ensureOK(resp, data: data)
        guard !data.isEmpty else { throw LocalWorkerError.badResponse("empty audio file") }
        let ext = try Self.validatedAudioExtension(
            data: data,
            contentType: resp.value(forHTTPHeaderField: "Content-Type"),
            fallbackFormat: fallbackFormat
        )
        return (data, ext)
    }

    /// Classifies one image and describes it if it is a chart, diagram or screenshot. The first call loads the model.
    func describeImage(png: Data, precedingParagraph: String, caption: String) async throws -> LocalWorkerImageReply {
        var req = URLRequest(url: endpoint("images/describe"), timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "image_base64": png.base64EncodedString(),
            "preceding_paragraph": precedingParagraph,
            "caption": caption,
        ])
        let (data, resp) = try await send(req)
        if resp.statusCode == 404 { throw ImageNarrationError.endpointMissing }
        try ensureOK(resp, data: data)
        do {
            return try JSONDecoder().decode(LocalWorkerImageReply.self, from: data)
        } catch {
            throw ImageNarrationError.invalidReply("it wasn't in the expected format")
        }
    }

    public func cancelJob(jobID: String) async {
        let encoded = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobID
        var req = URLRequest(url: endpoint("jobs/\(encoded)"), timeoutInterval: 5)
        req.httpMethod = "DELETE"
        _ = try? await transport.send(req)
    }

    // MARK: Helpers

    private func endpoint(_ path: String) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) ?? URLComponents()
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = basePath + "/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return comps.url ?? baseURL.appendingPathComponent(path)
    }

    private func resolve(pathOrURL: String?) throws -> URL? {
        guard let raw = pathOrURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.contains("://") {
            guard let url = URL(string: raw), Self.isLoopbackURL(url) else {
                throw LocalWorkerError.nonLoopbackURL(raw)
            }
            return url
        }
        return endpoint(raw)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let url = request.url, !Self.isLoopbackURL(url) {
            throw LocalWorkerError.nonLoopbackURL(url.absoluteString)
        }
        do {
            return try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as LocalWorkerError {
            throw e
        } catch {
            throw LocalWorkerError.unreachable(baseURL)
        }
    }

    private func ensureOK(_ response: HTTPURLResponse, data: Data) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw LocalWorkerError.http(response.statusCode, Self.errorMessage(from: data))
        }
    }

    private static func errorMessage(from data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let s = json["detail"] as? String { return s }
        if let s = json["error"] as? String { return s }
        if let e = json["error"] as? [String: Any], let m = e["message"] as? String { return m }
        return ""
    }

    /// Validates that the downloaded payload is a compressed MP3 or M4A audio file (by container header / MIME type).
    static func validatedAudioExtension(data: Data, contentType: String?, fallbackFormat: String?) throws -> String {
        let isMP4Box = data.count >= 8 && data[4..<8] == Data("ftyp".utf8)
        let isID3 = data.count >= 3 && data[0..<3] == Data("ID3".utf8)
        let isMP3Sync = data.count >= 2 && data[0] == 0xFF && (data[1] & 0xE0) == 0xE0

        if isMP4Box { return "m4a" }
        if isID3 || isMP3Sync { return "mp3" }

        let mime = (contentType ?? "").lowercased()
        let fmt = fallbackFormat?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        if (mime.hasPrefix("audio/mpeg") || mime.hasPrefix("audio/mp3")) && (fmt == nil || fmt == "mp3") {
            throw LocalWorkerError.badResponse("audio payload is not valid MP3 data")
        }
        if (mime.hasPrefix("audio/mp4") || mime.hasPrefix("audio/m4a") || mime.hasPrefix("audio/aac") || mime.hasPrefix("audio/x-m4a"))
            && (fmt == nil || fmt == "m4a") {
            throw LocalWorkerError.badResponse("audio payload is not valid M4A data")
        }
        throw LocalWorkerError.badResponse("unsupported or invalid audio format (\(mime.isEmpty ? "unknown" : mime))")
    }
}
