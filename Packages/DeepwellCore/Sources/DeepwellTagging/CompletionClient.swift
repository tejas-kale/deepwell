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
        let codexError: CodexBridgeError
        do {
            let text = try await bridge.text(instructions: system, input: user,
                                             effort: CodexBridgeClient.effort(forAnthropicEffort: effort),
                                             schema: schema, timeout: max(timeout, CodexBridgeClient.minimumTimeout))
            await reporter(.codex(succeeded: true, reachable: true))
            return text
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
                                           timeout: timeout, effort: effort, schema: schema)
    }
}
