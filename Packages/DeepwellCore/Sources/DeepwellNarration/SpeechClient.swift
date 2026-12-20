import Foundation
import DeepwellTagging

/// Which TTS backend serves a narration model.
public enum SpeechProvider: String, Codable, Equatable, Sendable {
    case openRouter
    case gemini

    public var displayName: String {
        switch self {
        case .openRouter: "OpenRouter"
        case .gemini: "Gemini"
        }
    }
}

public enum NarrationError: Error, Equatable, LocalizedError {
    case missingKey
    /// Provider, HTTP status and a short, redacted provider message.
    case api(SpeechProvider, Int, String)
    case badResponse(String)
    case network(String)
    /// Local Fish Audio narration is in the manifest but its audio file has not finished syncing from iCloud yet.
    case localAudioUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey: "No speech API key set. Add one in Settings (Accounts on the Mac)."
        case .api(let p, 402, let m): "\(p.displayName): out of credits (402)\(m.isEmpty ? "" : ": \(m)")"
        case .api(let p, let s, let m): "\(p.displayName) error \(s)\(m.isEmpty ? "" : ": \(m)")"
        case .badResponse(let m): "Unexpected speech reply: \(m)"
        case .network(let m): "Network error: \(m)"
        case .localAudioUnavailable(let m): "Local audio is still downloading from iCloud: \(m)"
        }
    }

    var isRetryable: Bool {
        switch self {
        case .api(_, let s, _): s == 429 || s >= 500
        case .network, .localAudioUnavailable: true
        default: false
        }
    }
}

/// Synthesised audio bytes and the container extension (`mp3` or `wav`) to save them under.
struct SpeechAudio: Equatable, Sendable {
    var data: Data
    var fileExtension: String
}

/// One short clip of `text` in the given voice: the ▶ preview in the pronunciation editor.
public func previewSpeech(_ text: String, settings: NarrationSettings, keys: APIKeyStore,
                          transport: HTTPTransport = URLSessionTransport()) async throws -> Data {
    try await SpeechClient(keys: keys, transport: transport, retryDelays: [1])
        .speak(text, model: settings.model, voice: settings.voice).data
}

/// Speech client supporting OpenRouter (`/api/v1/audio/speech`) and Google AI Studio / Gemini TTS
/// (`v1beta/models/{model}:generateContent` with `responseModalities: ["AUDIO"]`).
struct SpeechClient {
    static let openRouterEndpoint = URL(string: "https://openrouter.ai/api/v1/audio/speech")!
    static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/models"
    /// Delivery cue sent with every Gemini request as `speechMetadata.style`, so each stateless chunk gets the same tone
    /// and pace. Gemini 3.8 TTS reads `text` aloud verbatim, so the cue never goes there. It is part of the chunk key:
    /// changing it regenerates cached Gemini audio.
    static let geminiStyle = "Narrate in a calm, steady voice at an even, moderate pace."

    /// The style cue the model's provider is sent, if any.
    static func style(for model: String) -> String? {
        NarrationSettings.provider(for: model) == .gemini ? geminiStyle : nil
    }

    let keys: APIKeyStore
    let transport: HTTPTransport
    let retryDelays: [TimeInterval]

    func speak(_ text: String, model: String, voice: String) async throws -> SpeechAudio {
        var attempt = 0
        while true {
            do {
                switch NarrationSettings.provider(for: model) {
                case .openRouter: return try await onceOpenRouter(text, model: model, voice: voice)
                case .gemini: return try await onceGemini(text, model: model, voice: voice)
                }
            } catch let e as NarrationError where e.isRetryable && attempt < retryDelays.count {
                try await Task.sleep(nanoseconds: UInt64(retryDelays[attempt] * 1_000_000_000))
                attempt += 1
            }
        }
    }

    // MARK: OpenRouter

    private func onceOpenRouter(_ text: String, model: String, voice: String) async throws -> SpeechAudio {
        guard let key = keys.load(), !key.isEmpty else { throw NarrationError.missingKey }
        var req = URLRequest(url: Self.openRouterEndpoint, timeoutInterval: 300)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Deepwell", forHTTPHeaderField: "X-Title")
        let body: [String: Any] = ["model": model, "input": text, "voice": voice, "response_format": "mp3", "speed": 1]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await transport.send(req) }
        catch let e as NarrationError { throw e }
        catch { throw NarrationError.network(Self.redact(error.localizedDescription, key: key, text: text)) }
        guard (200..<300).contains(resp.statusCode) else {
            throw NarrationError.api(.openRouter, resp.statusCode, Self.redact(Self.message(data), key: key, text: text))
        }
        let type = (resp.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.hasPrefix("audio/mpeg") || type.hasPrefix("audio/mp3") else {
            throw NarrationError.badResponse("expected MP3 audio, got \(type.isEmpty ? "no content type" : type)")
        }
        guard !data.isEmpty else { throw NarrationError.badResponse("empty audio") }
        return SpeechAudio(data: data, fileExtension: "mp3")
    }

    // MARK: Gemini (Google AI Studio)

    private func onceGemini(_ text: String, model: String, voice: String) async throws -> SpeechAudio {
        guard let key = keys.load(), !key.isEmpty else { throw NarrationError.missingKey }
        let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        guard let url = URL(string: "\(Self.geminiBaseURL)/\(encodedModel):generateContent") else {
            throw NarrationError.badResponse("invalid Gemini model ID")
        }
        var req = URLRequest(url: url, timeoutInterval: 300)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "contents": [
                ["role": "user", "parts": [["text": text, "speechMetadata": ["style": Self.geminiStyle]]]]
            ],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": [
                            "voiceName": voice
                        ]
                    ]
                ]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await transport.send(req) }
        catch let e as NarrationError { throw e }
        catch { throw NarrationError.network(Self.redact(error.localizedDescription, key: key, text: text)) }
        guard (200..<300).contains(resp.statusCode) else {
            throw NarrationError.api(.gemini, resp.statusCode, Self.redact(Self.message(data), key: key, text: text))
        }
        return try Self.parseGeminiAudio(data)
    }

    /// Extracts base64 audio from Gemini `generateContent` JSON.
    /// Gemini 3.8 Flash and Flash-Lite TTS return `audio/wav` with a RIFF header by default;
    /// if raw PCM (`audio/L16` / `audio/pcm`) is ever returned, wraps it in a standard 44-byte RIFF WAV header.
    static func parseGeminiAudio(_ data: Data) throws -> SpeechAudio {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let inline = parts.compactMap({ $0["inlineData"] as? [String: Any] }).first,
              let b64 = inline["data"] as? String else {
            throw NarrationError.badResponse("missing inlineData audio in Gemini reply")
        }
        guard let raw = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !raw.isEmpty else {
            throw NarrationError.badResponse("empty or invalid base64 audio in Gemini reply")
        }
        let mime = (inline["mimeType"] as? String ?? "").lowercased()
        if mime.hasPrefix("audio/mpeg") || mime.hasPrefix("audio/mp3") {
            return SpeechAudio(data: raw, fileExtension: "mp3")
        }
        if raw.prefix(4) == Data("RIFF".utf8) || mime.hasPrefix("audio/wav") || mime.hasPrefix("audio/x-wav") {
            return SpeechAudio(data: raw, fileExtension: "wav")
        }
        if mime.contains("l16") || mime.contains("pcm") || mime.isEmpty {
            let rate = Self.pcmSampleRate(from: mime) ?? 24_000
            return SpeechAudio(data: Self.wrapPCMAsWAV(raw, sampleRate: rate), fileExtension: "wav")
        }
        throw NarrationError.badResponse("unsupported Gemini audio type: \(mime)")
    }

    /// Parses `rate=24000` from a MIME type such as `audio/L16;codec=pcm;rate=24000`.
    static func pcmSampleRate(from mimeType: String) -> UInt32? {
        for part in mimeType.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[0].lowercased() == "rate", let r = UInt32(kv[1]), r > 0 { return r }
        }
        return nil
    }

    /// Wraps 16-bit signed little-endian mono PCM in a 44-byte RIFF/WAVE header.
    static func wrapPCMAsWAV(_ pcm: Data, sampleRate: UInt32 = 24_000) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let riffSize = 36 + dataSize

        var out = Data(capacity: 44 + pcm.count)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        out.append(contentsOf: "WAVE".utf8)
        out.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        out.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        out.append(pcm)
        return out
    }

    /// `{"error": "..."}` or `{"error": {"code": ..., "message": "..."}}`.
    private static func message(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let s = json["error"] as? String { return s }
        if let e = json["error"] as? [String: Any] {
            return [e["code"].map { "\($0)" }, e["message"] as? String].compactMap { $0 }.joined(separator: " ")
        }
        return ""
    }

    /// Never echo the key or the request text; strip control characters and keep it short.
    static func redact(_ s: String, key: String, text: String) -> String {
        var m = s.replacingOccurrences(of: key, with: "[redacted]")
        if !text.isEmpty { m = m.replacingOccurrences(of: text, with: "[redacted request text]") }
        m = m.replacingOccurrences(of: #"[\x00-\x1f\x7f]+"#, with: " ", options: .regularExpression)
        return String(m.trimmingCharacters(in: .whitespaces).prefix(240))
    }
}
