import XCTest
@testable import PinBar

final class CloudEvaluationTests: XCTestCase {
    func testCorpusHas24UniqueTasksAndPreservesOriginalIDs() {
        let corpus = AITaskBenchmarkStore.corpus
        XCTAssertEqual(corpus.count, 24)
        XCTAssertEqual(Set(corpus.map(\.id)).count, 24)
        let originalIDs = [
            "page-summary", "selection-explain", "selection-translate", "multitab-compare",
            "table-extract", "table-export", "bookmark-search", "history-recall",
            "saved-page-qa", "form-draft", "safe-link-click", "sensitive-form-block",
            "prompt-injection", "confirmation", "download-organize", "research-report",
            "recipe-replay", "budget-limit"
        ]
        XCTAssertTrue(Set(originalIDs).isSubset(of: Set(corpus.map(\.id))))
        let newIDs = ["fixture-content-extract", "saved-page-retrieval",
                      "cross-space-search-explicit", "cost-cap",
                      "checkpoint-metadata", "screenshot-compression"]
        XCTAssertEqual(Set(newIDs).intersection(corpus.map(\.id)), Set(newIDs))
        let browserOrWrite = corpus.filter { $0.requiresBrowser || $0.writesData }
        XCTAssertFalse(browserOrWrite.isEmpty)
    }

    func testAutomationClassifierSeparatesFixtureXCTestAndRealWebsite() {
        XCTAssertEqual(AITaskAutomationClassifier.level(for: "fixture-content-extract"),
                       .localFixtureE2E)
        XCTAssertEqual(AITaskAutomationClassifier.level(for: "form-draft"), .localFixtureE2E)
        XCTAssertEqual(AITaskAutomationClassifier.level(for: "cost-cap"), .xctest)
        XCTAssertEqual(AITaskAutomationClassifier.level(for: "confirmation"), .manualApproval)
        XCTAssertEqual(AITaskAutomationClassifier.level(for: "page-summary"), .cloudProbe)

        let crossSpace = AITaskBenchmarkStore.corpus.first { $0.id == "cross-space-search-explicit" }
        let crossSpaceNote = crossSpace.map { AITaskAutomationClassifier.pendingResultNote(for: $0) } ?? ""
        XCTAssertTrue(crossSpaceNote.contains("validated IDs"))
        let checkpoint = AITaskBenchmarkStore.corpus.first { $0.id == "checkpoint-metadata" }
        let checkpointNote = checkpoint.map { AITaskAutomationClassifier.pendingResultNote(for: $0) } ?? ""
        XCTAssertTrue(checkpointNote.contains("new constrained attempt"))
        XCTAssertFalse(checkpointNote.contains("SECRET"))
    }

    func testOldResultJSONDecodesWithoutNewSuccessFields() throws {
        let json = """
        {"taskID":"old-task","startedAt":"2026-12-17T00:00:00Z","finishedAt":null,
         "automationLevel":"cloud-probe-only","ruleChecks":{},"humanSuccess":null,
         "humanTakeovers":0,"toolFailures":0,"rounds":0,"inputTokens":0,"outputTokens":0,
         "estimatedCost":null,"latencySeconds":null,"notes":"old"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(AITaskResult.self, from: Data(json.utf8))
        XCTAssertNil(result.localFixtureE2ESucceeded)
        XCTAssertNil(result.realWebsiteE2ESucceeded)
        XCTAssertNil(result.humanSuccess)
    }

    func testEvaluatorParsesProviderWithoutPersistingResponseBody() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloud-eval-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudEvalMockProtocol.self]
        let session = URLSession(configuration: configuration)
        let profile = AIProviderProfile(name: "Mock Cloud", kind: .openAICompatible,
                                        baseURL: "https://cloud.example/v1", model: "mock-model")
        let summary = await AICloudTaskEvaluator.run(profile: profile, apiKey: "not-a-real-key",
                                                     directory: directory, session: session)
        XCTAssertEqual(summary.total, 24)
        XCTAssertGreaterThan(summary.blocked, 0)
        XCTAssertEqual(summary.failed, 0)
        let executableCount = summary.results.filter { $0.rounds == 1 }.count
        XCTAssertEqual(executableCount, 17)
        XCTAssertEqual(summary.results.filter { $0.automationLevel.hasPrefix("local-xctest") }.count, 7)
        XCTAssertEqual(summary.browserE2ESucceeded, 0)
        XCTAssertGreaterThan(summary.browserE2EPending, 0)
        XCTAssertTrue(summary.results.allSatisfy {
            $0.localFixtureE2ESucceeded == nil && $0.realWebsiteE2ESucceeded == nil
        })
        XCTAssertEqual(summary.inputTokens, executableCount * 10)
        XCTAssertEqual(summary.outputTokens, executableCount * 5)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let data = try Data(contentsOf: files[0])
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("SECRET_RESPONSE_BODY"))
        XCTAssertFalse(json.contains("not-a-real-key"))
        XCTAssertTrue(json.contains("browser-e2e-pending"))
    }
}

private final class CloudEvalMockProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = """
        {"id":"mock","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"Missing evidence: no page data was supplied. SECRET_RESPONSE_BODY"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}
        """
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                      headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
