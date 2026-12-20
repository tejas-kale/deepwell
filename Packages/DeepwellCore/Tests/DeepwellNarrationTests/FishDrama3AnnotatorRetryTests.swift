import Foundation
import XCTest
import DeepwellTagging
@testable import DeepwellNarration

final class FishDrama3AnnotatorRetryTests: XCTestCase {
    private final class SequencedTransport: HTTPTransport, @unchecked Sendable {
        enum Outcome: Sendable {
            case ok(String)
            case status(Int, String)
            case error(Error)
        }

        private let lock = NSLock()
        private var outcomes: [Outcome]
        private var _callCount = 0
        private let onCall: (@Sendable (Int) -> Void)?

        init(_ outcomes: [Outcome], onCall: (@Sendable (Int) -> Void)? = nil) {
            self.outcomes = outcomes
            self.onCall = onCall
        }

        var callCount: Int { lock.withLock { _callCount } }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (callIndex, outcome): (Int, Outcome) = lock.withLock {
                _callCount += 1
                let next = outcomes.isEmpty ? Outcome.status(500, "unexpected extra call") : outcomes.removeFirst()
                return (_callCount, next)
            }
            onCall?(callIndex)

            let url = request.url!
            switch outcome {
            case .ok(let text):
                let body: [String: Any] = [
                    "candidates": [
                        ["content": ["parts": [["text": text]]]]
                    ]
                ]
                let data = try JSONSerialization.data(withJSONObject: body)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (data, resp)
            case .status(let code, let message):
                let body: [String: Any] = ["error": ["message": message]]
                let data = try JSONSerialization.data(withJSONObject: body)
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (data, resp)
            case .error(let error):
                throw error
            }
        }
    }

    func testDefaultRetryDelaysUseBoundedExponentialBackoff() {
        XCTAssertEqual(FishDrama3Annotator.defaultRetryDelays, [1, 2, 4])
    }

    func testRetriesTransientNetworkErrorAndRecovers() async throws {
        let transport = SequencedTransport([
            .error(TaggingError.network("The request timed out.")),
            .error(TaggingError.network("Network connection was lost.")),
            .ok("[calm] Hello world."),
        ])
        let annotator = FishDrama3Annotator(
            apiKeyProvider: { "gm-test-key" },
            transport: transport,
            retryDelays: [0, 0, 0]
        )

        let result = try await annotator.annotateChunk(index: 0, text: "Hello world.")
        XCTAssertEqual(transport.callCount, 3)
        XCTAssertFalse(result.usedFallback)
        XCTAssertEqual(result.annotatedText, "[calm] Hello world.")
    }

    func testRetriesHTTP429AndRecovers() async throws {
        let transport = SequencedTransport([
            .status(429, "Resource exhausted"),
            .ok("[warm] Hello world."),
        ])
        let annotator = FishDrama3Annotator(
            apiKeyProvider: { "gm-test-key" },
            transport: transport,
            retryDelays: [0, 0, 0]
        )

        let result = try await annotator.annotateChunk(index: 0, text: "Hello world.")
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertFalse(result.usedFallback)
        XCTAssertEqual(result.annotatedText, "[warm] Hello world.")
    }

    func testRetriesHTTP5xxAndRecovers() async throws {
        let transport = SequencedTransport([
            .status(500, "Internal error"),
            .status(503, "Service unavailable"),
            .ok("[thoughtful] Hello world."),
        ])
        let annotator = FishDrama3Annotator(
            apiKeyProvider: { "gm-test-key" },
            transport: transport,
            retryDelays: [0, 0, 0]
        )

        let result = try await annotator.annotateChunk(index: 0, text: "Hello world.")
        XCTAssertEqual(transport.callCount, 3)
        XCTAssertFalse(result.usedFallback)
        XCTAssertEqual(result.annotatedText, "[thoughtful] Hello world.")
    }

    func testExhaustsRetriesOnPersistentNetworkFailureAndThrowsReadableError() async {
        let transport = SequencedTransport([
            .error(TaggingError.network("The request timed out.")),
            .error(TaggingError.network("The request timed out.")),
            .error(TaggingError.network("The request timed out.")),
        ])
        let annotator = FishDrama3Annotator(
            apiKeyProvider: { "gm-test-key" },
            transport: transport,
            retryDelays: [0, 0]
        )

        do {
            _ = try await annotator.annotateChunk(index: 0, text: "Hello world.")
            XCTFail("Expected persistent network failure to throw")
        } catch {
            XCTAssertEqual(transport.callCount, 3, "expected 1 initial attempt + 2 retries")
            XCTAssertEqual(error as? TaggingError, .network("The request timed out."))
            XCTAssertTrue(error.localizedDescription.contains("Network error"))
            XCTAssertTrue(error.localizedDescription.contains("timed out"))
        }
    }

    func testFailsFastOnNonRetryable4xxErrors() async {
        for status in [400, 401, 403] {
            let transport = SequencedTransport([
                .status(status, "Client error \(status)"),
                .ok("[calm] Should not be reached."),
            ])
            let annotator = FishDrama3Annotator(
                apiKeyProvider: { "gm-test-key" },
                transport: transport,
                retryDelays: [0, 0, 0]
            )

            do {
                _ = try await annotator.annotateChunk(index: 0, text: "Hello world.")
                XCTFail("Expected HTTP \(status) to throw")
            } catch {
                XCTAssertEqual(transport.callCount, 1, "HTTP \(status) must not be retried")
                if case LocalWorkerError.http(let code, _) = error {
                    XCTAssertEqual(code, status)
                } else {
                    XCTFail("Expected LocalWorkerError.http(\(status)), got \(error)")
                }
            }
        }
    }

    func testStopsPromptlyOnCancellationBetweenRetries() async {
        let firstAttemptReached = expectation(description: "first attempt reached")
        let transport = SequencedTransport(
            [
                .error(TaggingError.network("Temporary timeout")),
                .ok("[calm] Should not be called."),
            ],
            onCall: { call in
                if call == 1 { firstAttemptReached.fulfill() }
            }
        )
        let annotator = FishDrama3Annotator(
            apiKeyProvider: { "gm-test-key" },
            transport: transport,
            retryDelays: [10, 10]
        )

        let started = Date()
        let task = Task {
            try await annotator.annotateChunk(index: 0, text: "Hello world.")
        }

        await fulfillment(of: [firstAttemptReached], timeout: 2.0)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertEqual(transport.callCount, 1, "cancelled task must not start a retry attempt")
            XCTAssertLessThan(Date().timeIntervalSince(started), 2.0, "cancellation must interrupt backoff promptly")
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }
}
