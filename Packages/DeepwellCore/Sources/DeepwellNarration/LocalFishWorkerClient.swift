import Foundation
import DeepwellTagging

/// Health status reported by the local Fish Audio worker (`GET /health`).
public struct LocalWorkerHealth: Codable, Equatable, Sendable {
    public var status: String
    public var ready: Bool
    public var modelID: String?
    public var annotatorModelID: String?
    public var mlxAudioAvailable: Bool
    public var ffmpegAvailable: Bool
    public var referenceClipReady: Bool
    public var busy: Bool
    public var activeJobID: String?

    enum CodingKeys: String, CodingKey {
        case status
        case ready
        case modelID = "model_id"
        case annotatorModelID = "annotator_model_id"
        case mlxAudioAvailable = "mlx_audio_available"
        case ffmpegAvailable = "ffmpeg_available"
        case referenceClipReady = "reference_clip_ready"
        case busy
        case activeJobID = "active_job_id"
    }

    public init(
        status: String = "ok",
        ready: Bool = true,
        modelID: String? = nil,
        annotatorModelID: String? = nil,
        mlxAudioAvailable: Bool = true,
        ffmpegAvailable: Bool = true,
        referenceClipReady: Bool = true,
        busy: Bool = false,
        activeJobID: String? = nil
    ) {
        self.status = status
        self.ready = ready
        self.modelID = modelID
        self.annotatorModelID = annotatorModelID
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
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        annotatorModelID = try c.decodeIfPresent(String.self, forKey: .annotatorModelID)
        mlxAudioAvailable = try c.decodeIfPresent(Bool.self, forKey: .mlxAudioAvailable) ?? false
        ffmpegAvailable = try c.decodeIfPresent(Bool.self, forKey: .ffmpegAvailable) ?? false
        referenceClipReady = try c.decodeIfPresent(Bool.self, forKey: .referenceClipReady) ?? false
        busy = try c.decodeIfPresent(Bool.self, forKey: .busy) ?? false
        activeJobID = try c.decodeIfPresent(String.self, forKey: .activeJobID)
    }
}

/// Job status snapshot reported by `GET /jobs/{job_id}`.
public struct LocalWorkerJobStatus: Codable, Equatable, Sendable {
    public var jobID: String
    public var status: String
    public var completedParagraphs: Int
    public var totalParagraphs: Int
    public var error: String?
    public var audioURL: String?
    public var audioFormat: String?
    public var annotationURL: String?
    public var annotation: LocalWorkerAnnotationPayload?

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case status
        case completedParagraphs = "completed_paragraphs"
        case totalParagraphs = "total_paragraphs"
        case error
        case audioURL = "audio_url"
        case audioFormat = "audio_format"
        case annotationURL = "annotation_url"
        case annotation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decodeIfPresent(String.self, forKey: .jobID) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "queued"
        completedParagraphs = try c.decodeIfPresent(Int.self, forKey: .completedParagraphs) ?? 0
        totalParagraphs = try c.decodeIfPresent(Int.self, forKey: .totalParagraphs) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error)
        audioURL = try c.decodeIfPresent(String.self, forKey: .audioURL)
        audioFormat = try c.decodeIfPresent(String.self, forKey: .audioFormat)
        annotationURL = try c.decodeIfPresent(String.self, forKey: .annotationURL)
        annotation = try c.decodeIfPresent(LocalWorkerAnnotationPayload.self, forKey: .annotation)
    }
}

/// Errors returned when talking to the local Fish Audio HTTP worker.
public enum LocalWorkerError: Error, Equatable, LocalizedError {
    case invalidURL(String)
    case unreachable(URL)
    case http(Int, String)
    case jobFailed(String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid local worker URL: \(raw). Check Settings → Listen."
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

/// HTTP client for the isolated Fish Audio Drama 3 localhost worker (`tts-playground`).
public struct LocalFishWorkerClient: Sendable {
    public let baseURL: URL
    public let transport: HTTPTransport

    public init(baseURL: URL, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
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

    public func submitJob(itemID: String, title: String, text: String, paragraphs: [String]) async throws -> String {
        let url = endpoint("jobs")
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "item_id": itemID,
            "title": title,
            "text": text,
            "paragraphs": paragraphs,
        ]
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
        let url = resolve(pathOrURL: audioURL) ?? endpoint("jobs/\(encoded)/audio")
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "GET"
        let (data, resp) = try await send(req)
        try ensureOK(resp, data: data)
        guard !data.isEmpty else { throw LocalWorkerError.badResponse("empty audio file") }
        let ext = Self.fileExtension(contentType: resp.value(forHTTPHeaderField: "Content-Type"), fallbackFormat: fallbackFormat)
        return (data, ext)
    }

    public func downloadAnnotation(jobID: String, annotationURL: String?) async throws -> LocalWorkerAnnotationPayload {
        let encoded = jobID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobID
        let url = resolve(pathOrURL: annotationURL) ?? endpoint("jobs/\(encoded)/annotation")
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "GET"
        let (data, resp) = try await send(req)
        try ensureOK(resp, data: data)
        do {
            return try JSONDecoder().decode(LocalWorkerAnnotationPayload.self, from: data)
        } catch {
            throw LocalWorkerError.badResponse("invalid annotation JSON")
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

    private func resolve(pathOrURL: String?) -> URL? {
        guard let raw = pathOrURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return endpoint(raw)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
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

    private static func fileExtension(contentType: String?, fallbackFormat: String?) -> String {
        let mime = (contentType ?? "").lowercased()
        if mime.hasPrefix("audio/mpeg") || mime.hasPrefix("audio/mp3") { return "mp3" }
        if mime.hasPrefix("audio/mp4") || mime.hasPrefix("audio/m4a") || mime.hasPrefix("audio/aac") || mime.hasPrefix("audio/x-m4a") {
            return "m4a"
        }
        if let fmt = fallbackFormat?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(),
           fmt == "mp3" || fmt == "m4a" {
            return fmt
        }
        return "m4a"
    }
}
