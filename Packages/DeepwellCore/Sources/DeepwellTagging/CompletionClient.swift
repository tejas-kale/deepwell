import Foundation

/// The one seam every text model call goes through: tagging, the weekly menu and magazine splitting.
/// Production on the Mac: `CodexFirstClient` (Codex through codex-bridge, then Anthropic). iOS and tests: `AnthropicClient`.
public protocol CompletionClient: Sendable {
    /// - Parameters:
    ///   - model: the Anthropic model, used when the call goes to Anthropic.
    ///   - effort: Anthropic's `output_config.effort`; Codex uses the nearest of its levels, low when nil.
    ///   - schema: JSON Schema the reply must match.
    func complete(model: String, system: String, user: String, maxTokens: Int,
                  timeout: TimeInterval, effort: String?, schema: [String: Any]?) async throws -> String

    /// Like `complete`, but `parse` runs inside the provider boundary: a Codex reply that `parse` rejects counts as a
    /// Codex failure, so the call falls back to the API key instead of failing the feature.
    func complete<T>(model: String, system: String, user: String, maxTokens: Int,
                     timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                     parse: (String) throws -> T) async throws -> T

    /// Like `complete`, but a Codex reply that `codexAccepts` rejects falls back to the API key. The API reply is
    /// returned unchecked (the weekly menu validates and retries it itself, as before).
    func complete(model: String, system: String, user: String, maxTokens: Int,
                  timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                  codexAccepts: (String) -> Bool) async throws -> String
}

public extension CompletionClient {
    func complete(model: String, system: String, user: String, maxTokens: Int,
                  timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                  codexAccepts: (String) -> Bool) async throws -> String {
        try await complete(model: model, system: system, user: user, maxTokens: maxTokens,
                           timeout: timeout, effort: effort, schema: schema)
    }

    func complete<T>(model: String, system: String, user: String, maxTokens: Int,
                     timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                     parse: (String) throws -> T) async throws -> T {
        try parse(try await complete(model: model, system: system, user: user, maxTokens: maxTokens,
                                     timeout: timeout, effort: effort, schema: schema))
    }
}

extension AnthropicClient: CompletionClient {}

/// Tries Codex through `codex-bridge` first and falls back to the Anthropic key only when Codex can't answer.
/// Without a key the Codex error is thrown (as `TaggingError.codex`), not "no API key".
public struct CodexFirstClient: CompletionClient {
    let bridge: CodexBridgeClient
    let fallback: AnthropicClient
    let reporter: CodexBridgeReporter

    public init(bridge: CodexBridgeClient, fallback: AnthropicClient, reporter: @escaping CodexBridgeReporter = CodexBridgeReporting.none) {
        self.bridge = bridge
        self.fallback = fallback
        self.reporter = reporter
    }

    public func complete(model: String, system: String, user: String, maxTokens: Int,
                         timeout: TimeInterval, effort: String?, schema: [String: Any]?) async throws -> String {
        try await complete(model: model, system: system, user: user, maxTokens: maxTokens, timeout: timeout,
                           effort: effort, schema: schema, parse: { $0 })
    }

    public func complete<T>(model: String, system: String, user: String, maxTokens: Int,
                            timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                            parse: (String) throws -> T) async throws -> T {
        try await complete(model: model, system: system, user: user, maxTokens: maxTokens, timeout: timeout,
                           effort: effort, schema: schema, parseCodex: parse, parseFallback: parse)
    }

    public func complete(model: String, system: String, user: String, maxTokens: Int,
                         timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                         codexAccepts: (String) -> Bool) async throws -> String {
        try await complete(model: model, system: system, user: user, maxTokens: maxTokens, timeout: timeout,
                           effort: effort, schema: schema,
                           parseCodex: { reply in
                               guard codexAccepts(reply) else { throw TaggingError.malformedResponse }
                               return reply
                           },
                           parseFallback: { $0 })
    }

    private func complete<T>(model: String, system: String, user: String, maxTokens: Int,
                             timeout: TimeInterval, effort: String?, schema: [String: Any]?,
                             parseCodex: (String) throws -> T, parseFallback: (String) throws -> T) async throws -> T {
        let codexError: CodexBridgeError
        do {
            let text = try await bridge.text(instructions: system, input: user,
                                             effort: CodexBridgeClient.effort(forAnthropicEffort: effort),
                                             schema: schema, timeout: max(timeout, CodexBridgeClient.minimumTimeout))
            do {
                let value = try parseCodex(text)
                await reporter(.codex(succeeded: true, reachable: true))
                return value
            } catch {
                codexError = .badResponse("Codex reply could not be used (\(error.localizedDescription))")
            }
        } catch let e as CodexBridgeError {
            codexError = e
        } catch {
            codexError = .notRunning(error.localizedDescription)
        }
        try Task.checkCancellation()
        await reporter(.codex(succeeded: false, reachable: !codexError.isUnreachable))
        guard fallback.keys.load() != nil else {
            throw TaggingError.codex(codexError.errorDescription ?? "Codex failed.")
        }
        await reporter(.api(provider: "Anthropic"))
        return try await fallback.complete(model: model, system: system, user: user, maxTokens: maxTokens,
                                           timeout: timeout, effort: effort, schema: schema, parse: parseFallback)
    }
}
