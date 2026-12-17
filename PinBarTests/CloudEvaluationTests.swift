import XCTest
@testable import PinBar

final class CloudEvaluationTests: XCTestCase {
    func testCorpusClassificationHasRealBlockersAndLocalBudget() {
        let corpus = AITaskBenchmarkStore.corpus
        XCTAssertGreaterThanOrEqual(corpus.count, 18)
        let browserOrWrite = corpus.filter { $0.requiresBrowser || $0.writesData }
        XCTAssertFalse(browserOrWrite.isEmpty)
        XCTAssertTrue(corpus.contains { $0.id == "budget-limit" })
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
        XCTAssertEqual(summary.total, 18)
        XCTAssertGreaterThan(summary.blocked, 0)
        XCTAssertEqual(summary.failed, 0)
        let executableCount = summary.results.filter { $0.rounds == 1 }.count
        XCTAssertEqual(executableCount, 17)
        XCTAssertEqual(summary.browserE2ESucceeded, 0)
        XCTAssertGreaterThan(summary.browserE2EPending, 0)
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
