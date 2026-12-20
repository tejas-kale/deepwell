import Foundation
import Observation

/// Failure talking to `codex-bridge` (tejas-kale/cli-tools, `codex-bridge serve`).
public enum CodexBridgeError: Error, Equatable, LocalizedError {
    /// Nothing answered on the bridge address (not installed, LaunchAgent stopped, wrong port).
    case notRunning(String)
    /// The bridge answered but Codex failed (HTTP 502 with `error`, or another non-2xx reply).
    case failed(status: Int, message: String)
    /// The bridge replied 2xx without the expected field.
    case badResponse(String)
    /// The base URL is not loopback; the bridge only ever runs on 127.0.0.1.
    case nonLoopbackURL(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning: "Codex is not running (codex-bridge did not answer)."
        case .failed(let status, let message): message.isEmpty ? "Codex failed (HTTP \(status))." : "Codex failed: \(message)"
        case .badResponse(let detail): "Unexpected reply from codex-bridge: \(detail)"
        case .nonLoopbackURL(let raw): "codex-bridge must run on 127.0.0.1 (got \(raw))."
        }
    }

    /// True when the bridge itself could not be reached, as opposed to Codex failing behind it.
    public var isUnreachable: Bool {
        if case .notRunning = self { return true }
        return false
    }
}

/// Transport for codex-bridge: refuses any request or HTTP redirect that leaves loopback, so article text and prompts
/// can never be forwarded to another host by a 307/308 from the local port.
public final class LoopbackOnlyTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    public override init() { super.init() }

    public static func isLoopback(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard Self.isLoopback(request.url) else { throw CodexBridgeError.nonLoopbackURL(request.url?.absoluteString ?? "") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw TaggingError.network("non-HTTP response") }
            return (data, http)
        } catch let e as TaggingError {
            throw e
        } catch {
            throw TaggingError.network(error.localizedDescription)
        }
    }

    /// The redirect decision, split out so tests can check it without a server.
    public static func allowsRedirect(to request: URLRequest) -> Bool { isLoopback(request.url) }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // nil stops the redirect: the 3xx reply itself comes back and fails the call as a non-2xx status.
        completionHandler(Self.allowsRedirect(to: request) ? request : nil)
    }
}

/// HTTP client for `codex-bridge`: `GET /health`, `POST /v1/text`, `POST /v1/image` on 127.0.0.1:47615.
/// Every request carries `X-Codex-Bridge: 1` and a JSON body; the bridge refuses anything else.
public struct CodexBridgeClient: Sendable {
    public static let defaultBaseURL = URL(string: "http://127.0.0.1:47615")!
    /// Codex calls can take minutes (the CLI starts, thinks, then answers), so no call waits less than this.
    public static let minimumTimeout: TimeInterval = 300
    static let healthTimeout: TimeInterval = 3

    public let baseURL: URL
    let transport: HTTPTransport

    public init(baseURL: URL = CodexBridgeClient.defaultBaseURL, transport: HTTPTransport = LoopbackOnlyTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    /// "127.0.0.1:47615", for display.
    public var address: String {
        "\(baseURL.host ?? "127.0.0.1"):\(baseURL.port.map(String.init) ?? "80")"
    }

    /// True when the bridge answers `GET /health` with `{"ok": true}`.
    public func health() async -> Bool {
        guard var req = try? request(path: "health", timeout: Self.healthTimeout) else { return false }
        req.httpMethod = "GET"
        guard let (data, http) = try? await transport.send(req), (200..<300).contains(http.statusCode),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return obj["ok"] as? Bool == true
    }

    /// Runs one text call. `instructions` are trusted; `input` is untrusted data (Codex reads it as a separate block).
    /// - Parameters:
    ///   - effort: "minimal", "low", "medium" or "high".
    ///   - schema: JSON Schema the reply must match (the bridge passes it to `--output-schema`).
    public func text(instructions: String, input: String, effort: String = "low", model: String? = nil,
                     schema: [String: Any]? = nil, timeout: TimeInterval = CodexBridgeClient.minimumTimeout) async throws -> String {
        var body: [String: Any] = ["instructions": instructions, "input": input, "effort": effort]
        if let model { body["model"] = model }
        if let schema { body["schema"] = schema }
        let obj = try await post("v1/text", body: body, timeout: timeout)
        guard let text = obj["text"] as? String else { throw CodexBridgeError.badResponse("no text in reply") }
        return text
    }

    /// Generates one image and returns its PNG bytes.
    public func image(prompt: String, timeout: TimeInterval = CodexBridgeClient.minimumTimeout) async throws -> Data {
        let obj = try await post("v1/image", body: ["prompt": prompt], timeout: timeout)
        guard let b64 = obj["png_base64"] as? String,
              let png = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !png.isEmpty else {
            throw CodexBridgeError.badResponse("no image in reply")
        }
        return png
    }

    private func post(_ path: String, body: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        var req = try request(path: path, timeout: max(timeout, Self.minimumTimeout))
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, http: HTTPURLResponse
        do { (data, http) = try await transport.send(req) }
        catch let e as CodexBridgeError { throw e }
        catch { throw CodexBridgeError.notRunning(error.localizedDescription) }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(http.statusCode) else {
            throw CodexBridgeError.failed(status: http.statusCode, message: obj?["error"] as? String ?? "")
        }
        guard let obj else { throw CodexBridgeError.badResponse("reply is not a JSON object") }
        return obj
    }

    private func request(path: String, timeout: TimeInterval) throws -> URLRequest {
        guard LoopbackOnlyTransport.isLoopback(baseURL) else {
            throw CodexBridgeError.nonLoopbackURL(baseURL.absoluteString)
        }
        var req = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        req.setValue("1", forHTTPHeaderField: "X-Codex-Bridge")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return req
    }

    /// Codex takes minimal, low, medium or high. Anthropic's "xhigh" and "max" map to high; nil (no request) is low.
    public static func effort(forAnthropicEffort effort: String?) -> String {
        switch effort?.lowercased() {
        case "minimal": "minimal"
        case "medium": "medium"
        case "high", "xhigh", "max": "high"
        default: "low"
        }
    }
}

/// What a Codex-first call reports, so the status card and the status bar know which provider answered.
public enum CodexBridgeEvent: Equatable, Sendable {
    /// A `/health` check finished.
    case health(reachable: Bool)
    /// One Codex request finished. `reachable` is false when the bridge did not answer at all. `succeeded` is false
    /// when the bridge answered with an error, or with a reply the feature could not use.
    case codex(succeeded: Bool, reachable: Bool)
    /// A feature used an API key instead of Codex. `provider` is the display name ("Anthropic", "Gemini", "OpenRouter").
    case api(provider: String)
}

/// Receives events from Codex-first clients. The app forwards them to its `CodexBridgeStatus` on the main actor.
public typealias CodexBridgeReporter = @Sendable (CodexBridgeEvent) async -> Void

public enum CodexBridgeReporting {
    public static let none: CodexBridgeReporter = { _ in }
}

/// Which provider one operation (a tagging pass, a menu build, one narration job) fell back to, and why. Each
/// operation reports through its own ledger, so a fallback in one feature is never credited to another running at the
/// same time. Events are forwarded to the shared status as well.
public final class CodexCallLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var lastCodexReachable = true
    private var fallback: (provider: String, reason: String)?
    private let forward: CodexBridgeReporter

    public init(forwardingTo forward: @escaping CodexBridgeReporter = CodexBridgeReporting.none) {
        self.forward = forward
    }

    public var reporter: CodexBridgeReporter {
        { [self] event in
            record(event)
            await forward(event)
        }
    }

    public func record(_ event: CodexBridgeEvent) {
        lock.withLock {
            switch event {
            case .codex(let succeeded, let reachable):
                if !succeeded { lastCodexReachable = reachable }
            case .api(let provider):
                fallback = (provider, lastCodexReachable ? "the Codex call failed" : "Codex is not running")
            case .health:
                break
            }
        }
    }

    /// Forget earlier fallbacks; call at the start of each pass.
    public func reset() { lock.withLock { fallback = nil; lastCodexReachable = true } }

    /// "with the Anthropic API because Codex is not running", or nil when this operation never fell back.
    public var fallbackPhrase: String? {
        lock.withLock { fallback.map { "with the \($0.provider) API because \($0.reason)" } }
    }
}

/// The app's view of the bridge: reachability, when it was last checked, and call counts since launch (memory only).
@Observable
@MainActor
public final class CodexBridgeStatus {
    public enum State: Equatable, Sendable { case unknown, connected, notRunning }

    /// What the sidebar card and the Accounts row show.
    public struct Presentation: Equatable, Sendable {
        public enum Dot: Equatable, Sendable { case green, orange, red, grey }
        public let dot: Dot
        public let title: String
        /// "Checked 14:02", or "Not checked yet".
        public let detail: String
        /// True for the paused state, which is drawn in red.
        public let isPaused: Bool
        /// The text under the Accounts row.
        public let explanation: String
    }

    public private(set) var state: State = .unknown
    public private(set) var lastChecked: Date?
    public private(set) var codexCalls = 0
    public private(set) var apiCalls = 0
    public private(set) var isChecking = false
    /// A one-off status-bar message from a feature that fell back (set by the app's controllers).
    public var notice: String?

    public let client: CodexBridgeClient
    /// Whether any fallback key (Anthropic, OpenRouter, Gemini) is set. Settable so the app can point it at its
    /// observable key state once its controllers exist.
    public var hasAnyKey: () -> Bool
    private let now: () -> Date

    public init(client: CodexBridgeClient = CodexBridgeClient(), hasAnyKey: @escaping () -> Bool,
                now: @escaping () -> Date = Date.init) {
        self.client = client
        self.hasAnyKey = hasAnyKey
        self.now = now
    }

    public var isReachable: Bool { state == .connected }
    public var address: String { client.address }

    /// Forwards events from any thread to this object, awaiting the main actor so counts are current when a call returns.
    public nonisolated var reporter: CodexBridgeReporter {
        { [weak self] event in await self?.record(event) }
    }

    /// Checks `/health` now and returns whether the bridge answered.
    @discardableResult
    public func checkNow() async -> Bool {
        isChecking = true
        defer { isChecking = false }
        let ok = await client.health()
        record(.health(reachable: ok))
        return ok
    }

    public func record(_ event: CodexBridgeEvent) {
        switch event {
        case .health(let reachable):
            state = reachable ? .connected : .notRunning
            lastChecked = now()
        case .codex(_, let reachable):
            // Every request the bridge answered counts, whether or not Codex succeeded.
            if reachable { codexCalls += 1 }
            state = reachable ? .connected : .notRunning
            lastChecked = now()
        case .api:
            apiCalls += 1
        }
    }

    public var presentation: Presentation {
        let detail = lastChecked.map { "Checked \($0.formatted(date: .omitted, time: .shortened))" } ?? "Not checked yet"
        switch state {
        case .connected:
            return Presentation(dot: .green, title: "Connected", detail: detail, isPaused: false,
                                explanation: "AI features use Codex on your ChatGPT login. API keys below are used only when Codex can't answer.")
        case .notRunning where hasAnyKey():
            return Presentation(dot: .orange, title: "Not running, using API keys", detail: detail, isPaused: false,
                                explanation: "codex-bridge is not answering on \(address), so AI features use the API keys below. Install it with codex-bridge install (docs/tagging.md).")
        case .notRunning:
            return Presentation(dot: .red, title: "Not running, AI features paused", detail: detail, isPaused: true,
                                explanation: "codex-bridge is not answering on \(address) and no API key is set, so tagging, the weekly menu, magazine splitting, audio cues and Kindle covers are paused.")
        case .unknown:
            return Presentation(dot: .grey, title: "Checking…", detail: detail, isPaused: false,
                                explanation: "Deepwell checks codex-bridge on \(address) at launch, before each tagging pass and on Check Now.")
        }
    }
}
