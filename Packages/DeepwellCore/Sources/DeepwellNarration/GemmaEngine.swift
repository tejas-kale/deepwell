import Foundation
#if os(macOS)
import CLiteRTLM
#endif

/// App-managed storage for the on-device Gemma 4 E2B LiteRT-LM model file.
public enum GemmaModelStorage {
    public static let modelFilename = "gemma-4-E2B-it.litertlm"
    public static let modelRepo = "litert-community/gemma-4-E2B-it-litert-lm"
    public static let modelDownloadURL = URL(
        string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm"
    )!

    /// Application Support directory inside the app container (`.../Application Support/Deepwell/Models`).
    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("Deepwell", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// Default path to `gemma-4-E2B-it.litertlm` inside app-managed storage.
    public static func defaultModelURL(fileManager: FileManager = .default) -> URL {
        defaultDirectory(fileManager: fileManager).appendingPathComponent(modelFilename)
    }

    /// Writable cache directory for LiteRT-LM compiled GPU artefacts inside the app container.
    public static func cacheDirectory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("Deepwell", isDirectory: true)
            .appendingPathComponent("LiteRTLM", isDirectory: true)
    }

    /// True when a non-empty model file exists at `url`.
    public static func isModelInstalled(at url: URL = defaultModelURL(), fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    /// Copies a user-selected `.litertlm` file into app-managed storage, replacing any older copy.
    public static func importModel(
        from sourceURL: URL,
        to destinationURL: URL = defaultModelURL(),
        fileManager: FileManager = .default
    ) throws {
        let parent = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let stagingURL = parent.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: stagingURL) }
        try fileManager.copyItem(at: sourceURL, to: stagingURL)
        if fileManager.fileExists(atPath: destinationURL.path) {
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagingURL)
        } else {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
        }
    }

    /// Removes the installed model file if present.
    public static func removeModel(at url: URL = defaultModelURL(), fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }
}

/// Errors produced by the in-process Gemma 4 E2B runtime.
public enum GemmaError: Error, Equatable, LocalizedError {
    case modelMissing(URL)
    case loadFailed(String)
    case inferenceFailed(String)
    case invalidReply(String)
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .modelMissing:
            return "Gemma 4 E2B model file (\(GemmaModelStorage.modelFilename)) isn't installed. Download or import it in Settings → Listen."
        case .loadFailed(let detail):
            return detail.isEmpty ? "Gemma 4 E2B couldn't be loaded." : "Gemma 4 E2B couldn't be loaded: \(detail)"
        case .inferenceFailed(let detail):
            return detail.isEmpty ? "Gemma 4 E2B inference failed." : "Gemma 4 E2B inference failed: \(detail)"
        case .invalidReply(let detail):
            return detail.isEmpty ? "Gemma 4 E2B's reply couldn't be used." : "Gemma 4 E2B's reply couldn't be used: \(detail)"
        case .unsupportedPlatform:
            return "In-process Gemma 4 E2B is only available on macOS."
        }
    }

    /// True when retrying other items in the same run cannot succeed without fixing the model first.
    public var isFatalForRun: Bool {
        switch self {
        case .modelMissing, .loadFailed, .unsupportedPlatform:
            return true
        case .inferenceFailed, .invalidReply:
            return false
        }
    }
}

/// Sampling parameters for one constrained JSON turn with Gemma 4 E2B.
public struct GemmaSamplerConfig: Equatable, Sendable {
    public var topK: Int
    public var topP: Float
    public var temperature: Float
    public var seed: Int

    public init(topK: Int, topP: Float, temperature: Float, seed: Int = 0) {
        self.topK = topK
        self.topP = topP
        self.temperature = temperature
        self.seed = seed
    }

    /// Greedy deterministic sampling used for classification and quote speaker/gender lookups.
    public static let deterministic = GemmaSamplerConfig(topK: 1, topP: 1.0, temperature: 0.0)

    /// Slightly varied sampling used for spoken image descriptions.
    public static let narration = GemmaSamplerConfig(topK: 40, topP: 0.9, temperature: 0.3)
}

/// Thin seam over one loaded LiteRT-LM engine instance.
public protocol GemmaInferenceSession: Sendable {
    func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) async throws -> String

    func close() async
}

/// Shared interface consumed by `GemmaImageDescriber` and `GemmaQuoteSpeakerResolver`.
public protocol GemmaJSONGenerating: Sendable {
    func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) async throws -> String
}

/// Manages one on-demand Gemma 4 E2B engine shared between image descriptions and quote speaker attribution.
/// Loads on first use, serialises requests one at a time, unloads after `idleUnloadInterval` seconds without a request
/// (0 disables the timer), and unloads immediately when `unload()` is called before Fish Audio synthesis runs.
public actor GemmaEngine: GemmaJSONGenerating {
    public typealias SessionLoader = @Sendable () async throws -> any GemmaInferenceSession

    public static let defaultIdleUnloadInterval: TimeInterval = 180.0

    private let idleUnloadInterval: TimeInterval
    private let loader: SessionLoader

    private var session: (any GemmaInferenceSession)?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var idleTask: Task<Void, Never>?
    private var activityToken: UInt64 = 0

    public init(
        modelURL: @escaping @Sendable () -> URL = { GemmaModelStorage.defaultModelURL() },
        cacheDirectory: @escaping @Sendable () -> URL = { GemmaModelStorage.cacheDirectory() },
        idleUnloadInterval: TimeInterval = defaultIdleUnloadInterval
    ) {
        self.idleUnloadInterval = idleUnloadInterval
        self.loader = {
            try await Self.defaultSessionLoader(modelURL: modelURL(), cacheDirectory: cacheDirectory())
        }
    }

    public init(
        idleUnloadInterval: TimeInterval = defaultIdleUnloadInterval,
        loader: @escaping SessionLoader
    ) {
        self.idleUnloadInterval = idleUnloadInterval
        self.loader = loader
    }

    /// True when the underlying model session is currently loaded in memory.
    public var isLoaded: Bool {
        session != nil
    }

    /// Runs one constrained JSON inference turn, loading the model on demand if needed.
    public func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int = 256
    ) async throws -> String {
        try Task.checkCancellation()
        await acquireTurn()
        cancelIdleTimer()
        defer {
            releaseTurn()
            scheduleIdleUnload()
        }

        try Task.checkCancellation()
        let activeSession: any GemmaInferenceSession
        if let existing = session {
            activeSession = existing
        } else {
            let loaded = try await loader()
            session = loaded
            activeSession = loaded
        }

        try Task.checkCancellation()
        return try await activeSession.generateJSON(
            imagePNG: imagePNG,
            prompt: prompt,
            schemaJSON: schemaJSON,
            sampler: sampler,
            maxOutputTokens: maxOutputTokens
        )
    }

    /// Frees the engine if it is loaded and idle. Never blocks or interrupts an active inference call.
    @discardableResult
    public func unload() async -> Bool {
        guard !busy else { return false }
        return await unloadLocked()
    }

    // MARK: Internals

    private func acquireTurn() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseTurn() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            busy = false
        }
    }

    private func cancelIdleTimer() {
        activityToken &+= 1
        idleTask?.cancel()
        idleTask = nil
    }

    private func scheduleIdleUnload() {
        guard !busy, session != nil, idleUnloadInterval > 0 else { return }
        activityToken &+= 1
        let expectedToken = activityToken
        let delay = idleUnloadInterval
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            await self?.unloadIfIdle(expectedToken: expectedToken)
        }
    }

    private func unloadIfIdle(expectedToken: UInt64) async {
        guard !busy, activityToken == expectedToken else { return }
        _ = await unloadLocked()
    }

    private func unloadLocked() async -> Bool {
        cancelIdleTimer()
        guard let existing = session else { return false }
        session = nil
        await existing.close()
        return true
    }

    private static func defaultSessionLoader(
        modelURL: URL,
        cacheDirectory: URL
    ) async throws -> any GemmaInferenceSession {
        guard GemmaModelStorage.isModelInstalled(at: modelURL) else {
            throw GemmaError.modelMissing(modelURL)
        }
        #if os(macOS)
        return try await LiteRTLMGemmaSession.load(modelURL: modelURL, cacheDirectory: cacheDirectory)
        #else
        throw GemmaError.unsupportedPlatform
        #endif
    }
}

#if os(macOS)
/// Native macOS LiteRT-LM session backed by Google's `CLiteRTLM_mac.xcframework` on Metal GPU.
final class LiteRTLMGemmaSession: GemmaInferenceSession, @unchecked Sendable {
    private let lock = NSLock()
    private var engineHandle: OpaquePointer?

    private init(engineHandle: OpaquePointer) {
        self.engineHandle = engineHandle
    }

    deinit {
        closeSync()
    }

    static func load(modelURL: URL, cacheDirectory: URL) async throws -> LiteRTLMGemmaSession {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            _ = litert_lm_set_min_log_level(kLiteRtLmLogSeverityError)

            var settings: OpaquePointer?
            try checkStatus(
                litert_lm_engine_settings_create(modelURL.path, "gpu", "gpu", nil, &settings),
                context: "engine settings",
                makeError: GemmaError.loadFailed
            )
            guard let settings else {
                throw GemmaError.loadFailed("engine settings handle was null")
            }
            defer { litert_lm_engine_settings_delete(settings) }

            try checkStatus(
                litert_lm_engine_settings_set_cache_dir(settings, cacheDirectory.path),
                context: "cache directory",
                makeError: GemmaError.loadFailed
            )

            var engine: OpaquePointer?
            try checkStatus(
                litert_lm_engine_create(settings, &engine),
                context: "engine init",
                makeError: GemmaError.loadFailed
            )
            guard let engine else {
                throw GemmaError.loadFailed("engine handle was null")
            }
            return LiteRTLMGemmaSession(engineHandle: engine)
        }.value
    }

    func generateJSON(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) { [self] in
            try generateJSONSync(
                imagePNG: imagePNG,
                prompt: prompt,
                schemaJSON: schemaJSON,
                sampler: sampler,
                maxOutputTokens: maxOutputTokens
            )
        }.value
    }

    private func generateJSONSync(
        imagePNG: Data?,
        prompt: String,
        schemaJSON: String,
        sampler: GemmaSamplerConfig,
        maxOutputTokens: Int
    ) throws -> String {
        try lock.withLock {
            guard let engine = engineHandle else {
                throw GemmaError.inferenceFailed("engine has been unloaded")
            }

            var samplerParams: OpaquePointer?
            try Self.checkStatus(
                litert_lm_sampler_params_create(kLiteRtLmSamplerTypeTopP, &samplerParams),
                context: "sampler params",
                makeError: GemmaError.inferenceFailed
            )
            guard let samplerParams else {
                throw GemmaError.inferenceFailed("sampler params handle was null")
            }
            defer { litert_lm_sampler_params_delete(samplerParams) }

            try Self.checkStatus(
                litert_lm_sampler_params_set_top_k(samplerParams, Int32(max(1, sampler.topK))),
                context: "top_k",
                makeError: GemmaError.inferenceFailed
            )
            try Self.checkStatus(
                litert_lm_sampler_params_set_top_p(samplerParams, sampler.topP),
                context: "top_p",
                makeError: GemmaError.inferenceFailed
            )
            try Self.checkStatus(
                litert_lm_sampler_params_set_temperature(samplerParams, sampler.temperature),
                context: "temperature",
                makeError: GemmaError.inferenceFailed
            )
            try Self.checkStatus(
                litert_lm_sampler_params_set_seed(samplerParams, Int32(sampler.seed)),
                context: "seed",
                makeError: GemmaError.inferenceFailed
            )

            var sessionConfig: OpaquePointer?
            try Self.checkStatus(
                litert_lm_session_config_create(&sessionConfig),
                context: "session config",
                makeError: GemmaError.inferenceFailed
            )
            guard let sessionConfig else {
                throw GemmaError.inferenceFailed("session config handle was null")
            }
            defer { litert_lm_session_config_delete(sessionConfig) }

            try Self.checkStatus(
                litert_lm_session_config_set_sampler_params(sessionConfig, samplerParams),
                context: "session sampler params",
                makeError: GemmaError.inferenceFailed
            )

            var convConfig: OpaquePointer?
            try Self.checkStatus(
                litert_lm_conversation_config_create(&convConfig),
                context: "conversation config",
                makeError: GemmaError.inferenceFailed
            )
            guard let convConfig else {
                throw GemmaError.inferenceFailed("conversation config handle was null")
            }
            defer { litert_lm_conversation_config_delete(convConfig) }

            try Self.checkStatus(
                litert_lm_conversation_config_set_session_config(convConfig, sessionConfig),
                context: "conversation session config",
                makeError: GemmaError.inferenceFailed
            )
            try Self.checkStatus(
                litert_lm_conversation_config_set_constraint_provider(
                    convConfig, kLiteRtLmConstraintProviderTypeLlGuidance),
                context: "constraint provider",
                makeError: GemmaError.inferenceFailed
            )
            try Self.checkStatus(
                litert_lm_conversation_config_set_enable_constrained_decoding(convConfig, true),
                context: "enable constrained decoding",
                makeError: GemmaError.inferenceFailed
            )

            var conversation: OpaquePointer?
            try Self.checkStatus(
                litert_lm_conversation_create(engine, convConfig, &conversation),
                context: "conversation create",
                makeError: GemmaError.inferenceFailed
            )
            guard let conversation else {
                throw GemmaError.inferenceFailed("conversation handle was null")
            }
            defer { litert_lm_conversation_delete(conversation) }

            var optionalArgs: OpaquePointer?
            try Self.checkStatus(
                litert_lm_conversation_optional_args_create(&optionalArgs),
                context: "optional args",
                makeError: GemmaError.inferenceFailed
            )
            guard let optionalArgs else {
                throw GemmaError.inferenceFailed("optional args handle was null")
            }
            defer { litert_lm_conversation_optional_args_delete(optionalArgs) }

            try Self.checkStatus(
                litert_lm_conversation_optional_args_set_max_output_tokens(
                    optionalArgs, Int32(max(1, maxOutputTokens))),
                context: "max output tokens",
                makeError: GemmaError.inferenceFailed
            )
            try Self.checkStatus(
                litert_lm_conversation_optional_args_set_constraint(
                    optionalArgs, kLiteRtLmConstraintTypeJsonSchema, schemaJSON),
                context: "json schema constraint",
                makeError: GemmaError.inferenceFailed
            )

            let messageJSON = try Self.encodeMessageJSON(imagePNG: imagePNG, prompt: prompt)

            var response: OpaquePointer?
            try Self.checkStatus(
                litert_lm_conversation_send_message(conversation, messageJSON, nil, optionalArgs, &response),
                context: "send message",
                makeError: GemmaError.inferenceFailed
            )
            guard let response else {
                throw GemmaError.inferenceFailed("response handle was null")
            }
            defer { litert_lm_json_response_delete(response) }

            var responseCStr: UnsafePointer<CChar>?
            try Self.checkStatus(
                litert_lm_json_response_get_string(response, &responseCStr),
                context: "response string",
                makeError: GemmaError.inferenceFailed
            )
            guard let responseCStr else {
                throw GemmaError.inferenceFailed("response string was null")
            }

            let rawResponse = String(cString: responseCStr)
            return try Self.extractText(fromResponseJSON: rawResponse)
        }
    }

    func close() async {
        await Task.detached(priority: .utility) { [self] in
            closeSync()
        }.value
    }

    private func closeSync() {
        lock.lock()
        let handle = engineHandle
        engineHandle = nil
        lock.unlock()
        if let handle {
            litert_lm_engine_delete(handle)
        }
    }

    private static func encodeMessageJSON(imagePNG: Data?, prompt: String) throws -> String {
        var contents: [[String: Any]] = []
        if let imagePNG {
            contents.append(["type": "image", "blob": imagePNG.base64EncodedString()])
        }
        contents.append(["type": "text", "text": prompt])
        let payload: [String: Any] = ["role": "user", "content": contents]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let string = String(data: data, encoding: .utf8) else {
            throw GemmaError.inferenceFailed("could not encode message JSON")
        }
        return string
    }

    static func extractText(fromResponseJSON raw: String) throws -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = object["content"] as? [[String: Any]] else {
            throw GemmaError.invalidReply("response JSON did not contain content items")
        }
        let text = content.compactMap { part -> String? in
            guard (part["type"] as? String) == "text" else { return nil }
            return part["text"] as? String
        }.joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func checkStatus(
        _ status: LiteRtLmStatusCode,
        context: String,
        makeError: (String) -> GemmaError
    ) throws {
        guard status == kLiteRtLmStatusOk else {
            let detail = lastErrorMessage()
            throw makeError(detail.isEmpty ? "\(context) failed (status \(status.rawValue))" : detail)
        }
    }

    private static func lastErrorMessage() -> String {
        guard let ptr = litert_lm_get_last_error_message() else { return "" }
        return String(cString: ptr)
    }
}
#endif
