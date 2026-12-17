import XCTest
import CryptoKit
@testable import PinBar

// MARK: - Mock 网络

private final class AgentMockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: AIError.invalidRequest)
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension InputStream {
    func readAll() -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while hasBytesAvailable {
            let count = read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

// MARK: - 审批记录器

private final class ApprovalRecorder: AgentApprovalHandling {
    var requests: [AgentApprovalRequest] = []
    /// 每次审批的应答策略；默认批准。可在回调里修改文件以模拟"等待期间被改动"。
    var respond: ((AgentApprovalRequest) -> AgentApprovalDecision)?

    func requestApproval(_ request: AgentApprovalRequest,
                         completion: @escaping (AgentApprovalDecision) -> Void) {
        requests.append(request)
        completion(respond?(request) ?? .approved)
    }
}

/// 供注册表测试使用的桩工具。
private final class StubAgentTool: AgentToolExecuting {
    let definition: AIToolDefinition
    let requiresApproval: Bool

    init(name: String, requiresApproval: Bool = false) {
        self.definition = AIToolDefinition(name: name, description: "stub", parametersJSON: "{}")
        self.requiresApproval = requiresApproval
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        completion(.success("stub-ok"))
        return nil
    }
}

// MARK: - 测试

final class AgentCoreTests: XCTestCase {
    private var root: URL!
    private var outside: URL!
    private var policy: AgentPathPolicy!

    /// 各编排器测试共用的请求计数器（测试串行执行）。
    private static let requestCount = RequestCounter()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarAgentRoot-\(UUID().uuidString)", isDirectory: true)
        outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarAgentOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        policy = AgentPathPolicy(rootDirectory: root)
        AgentMockURLProtocol.requestHandler = nil
        Self.requestCount.reset()
    }

    override func tearDownWithError() throws {
        AgentMockURLProtocol.requestHandler = nil
        unsetenv("AGENT_CORE_TEST_SECRET")
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: outside)
        root = nil
        outside = nil
        policy = nil
    }

    private func writeRootFile(_ name: String, content: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func sha(_ text: String) -> String {
        AgentWriteFileTool.sha256Hex(Data(text.utf8))
    }

    private func toolContext(approval: AgentApprovalHandling) -> AgentToolContext {
        AgentToolContext(policy: policy, approval: approval, onApprovalRequested: nil)
    }

    private func makeProfile() -> AIProviderProfile {
        AIProviderProfile(name: "Test Provider",
                          kind: .openAICompatible,
                          baseURL: "https://example.com/v1",
                          model: "test-model",
                          isDefault: true)
    }

    private func makeMockClient() -> AIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AgentMockURLProtocol.self]
        return AIClient(sessionConfiguration: configuration)
    }

    private func jsonObject(from request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            data = try XCTUnwrap(stream.readAll())
        } else {
            data = Data()
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: SSE 构造

    private func textSSE(_ text: String, finishReason: String?) throws -> String {
        let reason: Any = finishReason ?? NSNull()
        let payload: [String: Any] = [
            "choices": [["delta": ["content": text], "finish_reason": reason]]
        ]
        return "data: " + String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)! + "\n\n"
    }

    private func toolCallSSE(callID: String, toolName: String, argumentsJSON: String) throws -> String {
        let payload: [String: Any] = [
            "choices": [[
                "delta": ["tool_calls": [[
                    "index": 0,
                    "id": callID,
                    "type": "function",
                    "function": ["name": toolName, "arguments": argumentsJSON]
                ]]],
                "finish_reason": NSNull()
            ]]
        ]
        return "data: " + String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)! + "\n\n"
    }

    private func stopSSE(_ reason: String) throws -> String {
        let payload: [String: Any] = ["choices": [["delta": [:], "finish_reason": reason]]]
        return "data: " + String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)! + "\n\n"
    }

    private func sseResponse(_ sse: String) throws -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(url: URL(string: "https://example.com/v1/chat/completions")!,
                                       statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        return (response, Data(sse.utf8))
    }

    // MARK: PathPolicy

    func testPathPolicyResolvesRelativeAndAliasAbsolutePaths() throws {
        let resolved = try policy.resolve("sub/dir/file.txt")
        XCTAssertTrue(resolved.path.hasPrefix(policy.rootPath + "/"))

        // 绝对路径经由 /var → /private/var 的 symlink 别名指向 root 内部时应当放行。
        let alias = FileManager.default.temporaryDirectory
            .appendingPathComponent(root.lastPathComponent)
            .appendingPathComponent("sub/dir/file.txt")
        let viaAlias = try policy.resolve(alias.path)
        XCTAssertEqual(viaAlias.path, resolved.path)
    }

    func testPathPolicyRejectsPathsOutsideRoot() {
        XCTAssertThrowsError(try policy.resolve("../escape.txt")) { error in
            XCTAssertEqual(error as? AgentToolError, .pathOutsideRoot("../escape.txt"))
        }
        XCTAssertThrowsError(try policy.resolve("/etc/hosts")) { error in
            XCTAssertEqual(error as? AgentToolError, .pathOutsideRoot("/etc/hosts"))
        }
        XCTAssertThrowsError(try policy.resolve("~/.zshrc")) { error in
            XCTAssertEqual(error as? AgentToolError, .pathOutsideRoot("~/.zshrc"))
        }
        XCTAssertThrowsError(try policy.resolve("")) { error in
            XCTAssertEqual(error as? AgentToolError, .invalidPath(""))
        }
    }

    func testPathPolicyAlwaysRejectsPasswordVaultEvenWhenItIsWorkingRoot() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let vault = home.appendingPathComponent("Library/Application Support/PinBar/Passwords/global-vault-v1.json")
        XCTAssertTrue(AgentPathPolicy.isSensitiveCredentialPath(vault))
        let permissiveRoot = AgentPathPolicy(rootDirectory: vault.deletingLastPathComponent())
        XCTAssertThrowsError(try permissiveRoot.resolve("global-vault-v1.json"))
        XCTAssertFalse(AgentPathPolicy.isSensitiveCredentialPath(root.appendingPathComponent("normal.txt")))
    }

    func testPathPolicyDetectsSymlinkEscape() throws {
        // root 内 symlink 指向 root 外的真实目录（用解析后的绝对路径做目标）。
        let link = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: outside.resolvingSymlinksInPath()
        )

        XCTAssertThrowsError(try policy.resolve("escape")) { error in
            XCTAssertEqual(error as? AgentToolError, .symlinkEscape("escape"))
        }
        XCTAssertThrowsError(try policy.resolve("escape/inner.txt")) { error in
            XCTAssertEqual(error as? AgentToolError, .symlinkEscape("escape/inner.txt"))
        }

        // root 内部互链应当放行。
        try "ok".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("a_link"),
            withDestinationURL: root.appendingPathComponent("a.txt")
        )
        let inside = try policy.resolve("a_link")
        XCTAssertTrue(inside.path.hasPrefix(policy.rootPath + "/"))
    }

    func testReadDataEnforces256KBLimit() throws {
        let url = root.appendingPathComponent("big.bin")
        try Data(count: 300 * 1024).write(to: url)

        let (data, truncated) = try policy.readData(at: url)
        XCTAssertTrue(truncated)
        XCTAssertEqual(data.count, 256 * 1024)

        try "small".write(to: root.appendingPathComponent("small.txt"), atomically: true, encoding: .utf8)
        let (smallData, smallTruncated) = try policy.readData(at: root.appendingPathComponent("small.txt"))
        XCTAssertFalse(smallTruncated)
        XCTAssertEqual(String(decoding: smallData, as: UTF8.self), "small")

        // 目录与不存在的文件应报错。
        XCTAssertThrowsError(try policy.readData(at: root))
        XCTAssertThrowsError(try policy.readData(at: root.appendingPathComponent("missing.txt")))
    }

    func testTruncatedTextKeepsUTF8BoundaryWithinLimit() {
        let text = String(repeating: "你", count: 12000) // 36000 字节
        let (clipped, truncated) = AgentPathPolicy.truncatedText(from: text)
        XCTAssertTrue(truncated)
        XCTAssertLessThanOrEqual(clipped.utf8.count, AgentPathPolicy.maxOutputBytes)
        XCTAssertFalse(clipped.contains("\u{FFFD}"))

        let (same, notTruncated) = AgentPathPolicy.truncatedText(from: "hello")
        XCTAssertFalse(notTruncated)
        XCTAssertEqual(same, "hello")
    }

    func testSimpleDiffShowsChangesAndTruncates() {
        let (noChangeText, noChangeTruncated) = AgentSimpleDiff.unified(oldText: "same", newText: "same")
        XCTAssertFalse(noChangeTruncated)
        XCTAssertEqual(noChangeText, LT("Agent", "diff.no_changes"))

        let (diff, truncated) = AgentSimpleDiff.unified(oldText: "A\nkeep1\nkeep2\nZ",
                                                        newText: "B\nkeep1\nkeep2\nY")
        XCTAssertFalse(truncated)
        XCTAssertTrue(diff.contains("- A"))
        XCTAssertTrue(diff.contains("+ B"))
        XCTAssertTrue(diff.contains("- Z"))
        XCTAssertTrue(diff.contains("+ Y"))
        XCTAssertTrue(diff.contains("keep1"))

        let longOld = (0..<600).map { "old\($0)" }.joined(separator: "\n")
        let longNew = (0..<600).map { "new\($0)" }.joined(separator: "\n")
        let (bigDiff, bigTruncated) = AgentSimpleDiff.unified(oldText: longOld, newText: longNew)
        XCTAssertTrue(bigTruncated)
        XCTAssertLessThanOrEqual(bigDiff.components(separatedBy: "\n").count, 210)
    }

    // MARK: 自动执行工具

    func testListDirectoryAndReadFileExecuteWithoutApproval() throws {
        try "alpha".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let recorder = ApprovalRecorder()

        let listTool = AgentListDirectoryTool(policy: policy)
        var listResult: Result<String, AgentToolError>?
        listTool.execute(argumentsJSON: #"{"path":"."}"#,
                         context: toolContext(approval: recorder)) { listResult = $0 }
        let listing = try XCTUnwrap(listResult).get()
        XCTAssertTrue(listing.contains("a.txt"))
        XCTAssertTrue(listing.contains("sub/"))
        XCTAssertEqual(recorder.requests.count, 0) // 自动执行，无审批

        let readTool = AgentReadFileTool(policy: policy)
        var readResult: Result<String, AgentToolError>?
        readTool.execute(argumentsJSON: #"{"path":"a.txt"}"#,
                         context: toolContext(approval: recorder)) { readResult = $0 }
        XCTAssertEqual(try XCTUnwrap(readResult).get(), "alpha")

        // 参数 JSON 错误
        var badResult: Result<String, AgentToolError>?
        readTool.execute(argumentsJSON: "{invalid",
                         context: toolContext(approval: recorder)) { badResult = $0 }
        XCTAssertEqual(try XCTUnwrap(badResult).asFailure(),
                       .invalidArguments("{invalid"))

        // 缺参数与未知文件
        var missingResult: Result<String, AgentToolError>?
        readTool.execute(argumentsJSON: "{}",
                         context: toolContext(approval: recorder)) { missingResult = $0 }
        XCTAssertEqual(try XCTUnwrap(missingResult).asFailure(), .missingParameter("path"))

        var notFoundResult: Result<String, AgentToolError>?
        readTool.execute(argumentsJSON: #"{"path":"nope.txt"}"#,
                         context: toolContext(approval: recorder)) { notFoundResult = $0 }
        XCTAssertEqual(try XCTUnwrap(notFoundResult).asFailure(),
                       .fileNotFound(root.appendingPathComponent("nope.txt").path))
    }

    // MARK: write_file

    func testWriteFileCreatesNewFileWithDiffAndSingleApproval() throws {
        let recorder = ApprovalRecorder()
        let tool = AgentWriteFileTool(policy: policy)
        let arguments = #"{"path":"new.txt","content":"hello\nworld","base_sha256":""}"#

        var result: Result<String, AgentToolError>?
        tool.execute(argumentsJSON: arguments,
                     context: toolContext(approval: recorder)) { result = $0 }

        let output = try XCTUnwrap(result).get()
        XCTAssertTrue(output.contains("new.txt"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("new.txt"), encoding: .utf8),
                       "hello\nworld")

        XCTAssertEqual(recorder.requests.count, 1)
        guard case .writeFile(let path, let diff, let isNewFile) = recorder.requests[0].kind else {
            return XCTFail("expected writeFile approval")
        }
        XCTAssertTrue(path.hasSuffix("/new.txt"))
        XCTAssertTrue(isNewFile) // 新文件标记
        XCTAssertTrue(diff.contains("+ hello"))
        XCTAssertTrue(diff.contains("+ world"))
    }

    func testWriteFileRejectsHashConflictsWithoutAskingApproval() throws {
        let existing = try writeRootFile("doc.txt", content: "v1")
        let recorder = ApprovalRecorder()
        let tool = AgentWriteFileTool(policy: policy)

        // 错误的 base hash → 冲突，且不弹审批。
        var wrongHash: Result<String, AgentToolError>?
        tool.execute(argumentsJSON:
                        #"{"path":"doc.txt","content":"v2","base_sha256":"\#(sha("v2"))"}"#,
                     context: toolContext(approval: recorder)) { wrongHash = $0 }
        XCTAssertEqual(try XCTUnwrap(wrongHash).asFailure(),
                       .hashConflict(provided: sha("v2"), actual: sha("v1")))
        XCTAssertEqual(recorder.requests.count, 0)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "v1")

        // base 为空（期待新建）但文件已存在。
        var expectedNew: Result<String, AgentToolError>?
        tool.execute(argumentsJSON: #"{"path":"doc.txt","content":"v2","base_sha256":""}"#,
                     context: toolContext(approval: recorder)) { expectedNew = $0 }
        XCTAssertEqual(try XCTUnwrap(expectedNew).asFailure(),
                       .expectedNewFileButExists(existing.path))
        XCTAssertEqual(recorder.requests.count, 0)

        // 期待覆盖但文件不存在。
        var missingFile: Result<String, AgentToolError>?
        tool.execute(argumentsJSON:
                        #"{"path":"ghost.txt","content":"x","base_sha256":"\#(sha("x"))"}"#,
                     context: toolContext(approval: recorder)) { missingFile = $0 }
        XCTAssertEqual(try XCTUnwrap(missingFile).asFailure(),
                       .hashConflict(provided: sha("x"), actual: "(missing)"))
        XCTAssertEqual(recorder.requests.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("ghost.txt").path))
    }

    func testWriteFileRecomputesHashBeforeWriting() throws {
        let existing = try writeRootFile("doc.txt", content: "A")
        let recorder = ApprovalRecorder()
        // 等待审批期间文件被外部改成 "B"，批准后写入前重算 hash 应放弃写入。
        recorder.respond = { _ in
            try? "B".write(to: existing, atomically: true, encoding: .utf8)
            return .approved
        }
        let tool = AgentWriteFileTool(policy: policy)

        var result: Result<String, AgentToolError>?
        tool.execute(argumentsJSON:
                        #"{"path":"doc.txt","content":"C","base_sha256":"\#(sha("A"))"}"#,
                     context: toolContext(approval: recorder)) { result = $0 }

        XCTAssertEqual(try XCTUnwrap(result).asFailure(), .changedDuringApproval)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "B")

        // 正常批准后写入成功。
        recorder.respond = nil
        recorder.requests.removeAll()
        var ok: Result<String, AgentToolError>?
        tool.execute(argumentsJSON:
                        #"{"path":"doc.txt","content":"C","base_sha256":"\#(sha("B"))"}"#,
                     context: toolContext(approval: recorder)) { ok = $0 }
        XCTAssertNoThrow(try XCTUnwrap(ok).get())
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "C")

        guard case .writeFile(_, let diff, let isNewFile) = recorder.requests[0].kind else {
            return XCTFail("expected writeFile approval")
        }
        XCTAssertFalse(isNewFile)
        XCTAssertTrue(diff.contains("- B"))
        XCTAssertTrue(diff.contains("+ C"))
    }

    // MARK: run_command

    func testRunCommandUsesFixedShellRestrictedEnvAndWorkingDirectory() throws {
        setenv("AGENT_CORE_TEST_SECRET", "leaked-value", 1)
        let recorder = ApprovalRecorder()
        let tool = AgentRunCommandTool(policy: policy)
        let command = "test -z \"$AGENT_CORE_TEST_SECRET\" && echo SECRET_ABSENT || echo SECRET_LEAKED; "
            + "test -n \"$PATH\" && echo PATH_OK || echo PATH_MISSING; pwd"

        let argumentsJSON = String(data: try JSONSerialization.data(
            withJSONObject: ["command": command]), encoding: .utf8)!
        let expectation = expectation(description: "run_command done")
        var result: Result<String, AgentToolError>?
        tool.execute(argumentsJSON: argumentsJSON,
                     context: toolContext(approval: recorder)) { outcome in
            result = outcome
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 15)

        let output = try XCTUnwrap(result).get()
        XCTAssertTrue(output.contains("SECRET_ABSENT"))
        XCTAssertFalse(output.contains("SECRET_LEAKED")) // 环境只传 PATH/HOME/LANG/TMPDIR
        XCTAssertTrue(output.contains("PATH_OK"))
        XCTAssertTrue(output.contains(policy.rootPath)) // cwd 固定在工作目录

        XCTAssertEqual(recorder.requests.count, 1)
        guard case .runCommand(let approvedCommand, let workingDirectory) = recorder.requests[0].kind else {
            return XCTFail("expected runCommand approval")
        }
        XCTAssertEqual(approvedCommand, command)
        XCTAssertEqual(workingDirectory, policy.rootPath)
    }

    func testRunCommandTimeoutTerminatesProcess() throws {
        let recorder = ApprovalRecorder()
        let tool = AgentRunCommandTool(policy: policy, timeout: 1)

        let started = Date()
        let expectation = expectation(description: "timeout")
        var result: Result<String, AgentToolError>?
        tool.execute(argumentsJSON: #"{"command":"sleep 3"}"#,
                     context: toolContext(approval: recorder)) { outcome in
            result = outcome
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 10)

        XCTAssertEqual(try XCTUnwrap(result).asFailure(), .commandTimedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testRunCommandCancelTerminatesProcess() throws {
        let recorder = ApprovalRecorder()
        let tool = AgentRunCommandTool(policy: policy)

        let started = Date()
        let expectation = expectation(description: "cancelled")
        var result: Result<String, AgentToolError>?
        let handle = tool.execute(argumentsJSON: #"{"command":"sleep 5"}"#,
                                  context: toolContext(approval: recorder)) { outcome in
            result = outcome
            expectation.fulfill()
        }
        XCTAssertNotNil(handle)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            handle?.cancel()
        }
        wait(for: [expectation], timeout: 10)

        XCTAssertEqual(try XCTUnwrap(result).asFailure(), .commandCancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    // MARK: Registry

    func testRegistryRejectsDuplicateBuiltinNames() throws {
        let registry = try AgentToolRegistry.withBuiltins(policy: policy)
        XCTAssertTrue(registry.toolNames.contains("write_file"))
        XCTAssertTrue(registry.toolNames.contains("run_command"))

        XCTAssertThrowsError(try registry.registerBuiltin(AgentListDirectoryTool(policy: policy))) { error in
            XCTAssertEqual(error as? AgentToolError, .duplicateToolName("list_directory"))
        }
        XCTAssertEqual(registry.definitions.count, 11)
    }

    func testRegistryRenamesConflictingExternalTools() throws {
        let registry = try AgentToolRegistry.withBuiltins(policy: policy)

        let registered = try registry.registerExternal(
            preferredPrefix: "mcp fs!!",
            baseName: "read_file"
        ) { name in
            StubAgentTool(name: name)
        }
        XCTAssertEqual(registered, "mcpfs__read_file")
        XCTAssertNotNil(registry.tool(named: "mcpfs__read_file"))
        XCTAssertNotNil(registry.tool(named: "read_file")) // 内置未被覆盖

        let second = try registry.registerExternal(
            preferredPrefix: "mcpfs",
            baseName: "read_file"
        ) { name in
            StubAgentTool(name: name)
        }
        XCTAssertEqual(second, "mcpfs__read_file_2")
        XCTAssertEqual(registry.definitions.count, 13)
    }

    // MARK: Orchestrator

    func testOrchestratorCompletesWithPlainText() throws {
        AgentMockURLProtocol.requestHandler = { [weak self] _ in
            let sse = try self!.textSSE("Hello ", finishReason: nil)
                + self!.textSSE("agent", finishReason: "stop")
                + "data: [DONE]\n\n"
            return try self!.sseResponse(sse)
        }

        let done = expectation(description: "finished")
        var events: [AgentTimelineEvent] = []
        let orchestrator = AgentOrchestrator(client: makeMockClient(),
                                             profile: makeProfile(),
                                             apiKey: nil,
                                             workingDirectory: root,
                                             registry: try AgentToolRegistry.withBuiltins(policy: policy),
                                             approvalHandler: nil) { event in
            events.append(event)
            if case .finished = event { done.fulfill() }
        }
        orchestrator.start(userText: "hi")
        wait(for: [done], timeout: 10)

        guard case .finished(let text)? = events.last else {
            return XCTFail("expected finished, got \(String(describing: events.last))")
        }
        XCTAssertEqual(text, "Hello agent")
        XCTAssertTrue(events.contains(.roundStarted(1)))
        XCTAssertTrue(events.contains(.assistantText("Hello ")))
    }

    func testRecipeToolScopeBlocksExecutionAndHidesOtherTools() throws {
        AgentMockURLProtocol.requestHandler = { [weak self] request in
            let count = Self.requestCount.increment()
            if count == 1 {
                let body = try self!.jsonObject(from: request)
                let tools = body["tools"] as? [[String: Any]]
                let names = tools?.compactMap { ($0["function"] as? [String: Any])?["name"] as? String } ?? []
                XCTAssertEqual(names, ["browser_read_page"])
                let sse = try self!.toolCallSSE(callID: "call_blocked",
                                                toolName: "run_command",
                                                argumentsJSON: #"{"command":"touch should-not-run"}"#)
                    + self!.stopSSE("tool_calls") + "data: [DONE]\n\n"
                return try self!.sseResponse(sse)
            }
            let sse = try self!.textSSE("stopped by scope", finishReason: "stop") + "data: [DONE]\n\n"
            return try self!.sseResponse(sse)
        }
        let done = expectation(description: "finished")
        var events: [AgentTimelineEvent] = []
        let orchestrator = AgentOrchestrator(
            client: makeMockClient(), profile: makeProfile(), apiKey: nil,
            workingDirectory: root,
            registry: try AgentToolRegistry.withBuiltins(policy: policy),
            approvalHandler: nil,
            recipeScope: AIRecipeScope(allowedDomains: [], allowedTools: ["browser_read_page"])
        ) { event in
            events.append(event)
            if case .finished = event { done.fulfill() }
        }
        orchestrator.start(userText: "try command")
        wait(for: [done], timeout: 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("should-not-run").path))
        XCTAssertTrue(events.contains { event in
            if case .toolFailed(let name, let message) = event {
                return name == "run_command" && message == AIRecipeError.toolNotAllowed.localizedDescription
            }
            return false
        })
    }

    func testOrchestratorFeedsBadArgumentsJSONBackAsToolResult() throws {
        AgentMockURLProtocol.requestHandler = { [weak self] request in
            let count = Self.requestCount.increment()
            let sse: String
            if count == 1 {
                sse = try self!.toolCallSSE(callID: "call_bad",
                                            toolName: "read_file",
                                            argumentsJSON: "{invalid")
                    + self!.stopSSE("tool_calls")
                    + "data: [DONE]\n\n"
            } else {
                sse = try self!.textSSE("done", finishReason: "stop") + "data: [DONE]\n\n"
            }
            if count == 2 {
                // 参数错误也作为 tool 消息回传给模型。
                let body = try self!.jsonObject(from: request)
                let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
                let toolMessages = messages.filter { ($0["role"] as? String) == "tool" }
                XCTAssertEqual(toolMessages.count, 1)
                XCTAssertEqual(toolMessages.first?["tool_call_id"] as? String, "call_bad")
            }
            return try self!.sseResponse(sse)
        }

        let done = expectation(description: "finished")
        var events: [AgentTimelineEvent] = []
        let orchestrator = AgentOrchestrator(client: makeMockClient(),
                                             profile: makeProfile(),
                                             apiKey: nil,
                                             workingDirectory: root,
                                             registry: try AgentToolRegistry.withBuiltins(policy: policy),
                                             approvalHandler: nil) { event in
            events.append(event)
            if case .finished = event { done.fulfill() }
        }
        orchestrator.start(userText: "read it")
        wait(for: [done], timeout: 10)

        XCTAssertTrue(events.contains { event in
            if case .toolFailed(let name, _) = event { return name == "read_file" }
            return false
        })
        guard case .finished(let text)? = events.last else {
            return XCTFail("expected finished")
        }
        XCTAssertEqual(text, "done")
    }

    func testOrchestratorFeedsRejectionBackWithoutRetryAndAsksEveryTime() throws {
        let recorder = ApprovalRecorder() // 一律拒绝
        recorder.respond = { _ in .rejected(reason: nil) }
        let arguments = #"{"path":"rejected.txt","content":"x","base_sha256":""}"#
        AgentMockURLProtocol.requestHandler = { [weak self] request in
            let count = Self.requestCount.increment()
            let sse: String
            if count <= 2 {
                sse = try self!.toolCallSSE(callID: "call_\(count)",
                                            toolName: "write_file",
                                            argumentsJSON: arguments)
                    + self!.stopSSE("tool_calls")
                    + "data: [DONE]\n\n"
            } else {
                sse = try self!.textSSE("ok", finishReason: "stop") + "data: [DONE]\n\n"
            }
            if count == 2 {
                // 拒绝结果回传给模型：第二条请求带 tool 角色 + call_id。
                let body = try self!.jsonObject(from: request)
                let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
                let toolMessages = messages.filter { ($0["role"] as? String) == "tool" }
                XCTAssertEqual(toolMessages.count, 1)
                XCTAssertEqual(toolMessages.first?["tool_call_id"] as? String, "call_1")
            }
            return try self!.sseResponse(sse)
        }

        let done = expectation(description: "finished")
        var events: [AgentTimelineEvent] = []
        let orchestrator = AgentOrchestrator(client: makeMockClient(),
                                             profile: makeProfile(),
                                             apiKey: nil,
                                             workingDirectory: root,
                                             registry: try AgentToolRegistry.withBuiltins(policy: policy),
                                             approvalHandler: recorder) { event in
            events.append(event)
            if case .finished = event { done.fulfill() }
        }
        orchestrator.start(userText: "write it")
        wait(for: [done], timeout: 10)

        let rejections = events.filter {
            if case .toolRejected = $0 { return true }
            return false
        }
        XCTAssertEqual(rejections.count, 2) // 两次请求各自拒绝，不自动重试
        XCTAssertEqual(recorder.requests.count, 2) // 每次都重新请求审批（无"永久允许"）
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("rejected.txt").path))
        guard case .finished(let text)? = events.last else {
            return XCTFail("expected finished")
        }
        XCTAssertEqual(text, "ok")
    }

    func testOrchestratorStopsAtMaxRounds() throws {
        let recorder = ApprovalRecorder() // 拒绝，逼迫模型持续调用
        recorder.respond = { _ in .rejected(reason: nil) }
        let arguments = #"{"path":"loop.txt","content":"x","base_sha256":""}"#
        AgentMockURLProtocol.requestHandler = { [weak self] _ in
            let count = Self.requestCount.increment()
            let sse = try self!.toolCallSSE(callID: "call_\(count)",
                                            toolName: "write_file",
                                            argumentsJSON: arguments)
                + self!.stopSSE("tool_calls")
                + "data: [DONE]\n\n"
            return try self!.sseResponse(sse)
        }

        let done = expectation(description: "finished")
        var events: [AgentTimelineEvent] = []
        let orchestrator = AgentOrchestrator(client: makeMockClient(),
                                             profile: makeProfile(),
                                             apiKey: nil,
                                             workingDirectory: root,
                                             registry: try AgentToolRegistry.withBuiltins(policy: policy),
                                             approvalHandler: recorder,
                                             maxRounds: 3) { event in
            events.append(event)
            if case .finished = event { done.fulfill() }
        }
        orchestrator.start(userText: "loop")
        wait(for: [done], timeout: 15)

        let rounds = events.compactMap {
            if case .roundStarted(let round) = $0 { return round }
            return nil
        }
        XCTAssertEqual(rounds, [1, 2, 3]) // 最多 3 轮即停
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("loop.txt").path))
    }

    func testOrchestratorCancelTerminatesRunningCommand() throws {
        let recorder = ApprovalRecorder() // 自动批准
        let registry = try AgentToolRegistry.withBuiltins(policy: policy)
        AgentMockURLProtocol.requestHandler = { [weak self] _ in
            let count = Self.requestCount.increment()
            let sse: String
            if count == 1 {
                sse = try self!.toolCallSSE(callID: "call_run",
                                            toolName: "run_command",
                                            argumentsJSON: #"{"command":"sleep 5"}"#)
                    + self!.stopSSE("tool_calls")
                    + "data: [DONE]\n\n"
            } else {
                sse = try self!.textSSE("never", finishReason: "stop") + "data: [DONE]\n\n"
            }
            return try self!.sseResponse(sse)
        }

        let started = Date()
        let done = expectation(description: "cancelled")
        var events: [AgentTimelineEvent] = []
        var orchestrator: AgentOrchestrator?
        orchestrator = AgentOrchestrator(client: makeMockClient(),
                                         profile: makeProfile(),
                                         apiKey: nil,
                                         workingDirectory: root,
                                         registry: registry,
                                         approvalHandler: recorder) { event in
            events.append(event)
            if case .toolStarted = event {
                orchestrator?.cancel() // 取消应终止正在运行的命令进程
            }
            if case .cancelled = event { done.fulfill() }
        }
        orchestrator?.start(userText: "run")
        wait(for: [done], timeout: 10)

        XCTAssertTrue(events.contains(.cancelled))
        XCTAssertLessThan(Date().timeIntervalSince(started), 4) // sleep 5 被提前终止
    }

    func testOrchestratorRecordsRecoveryMetadataAndCompletedTerminal() throws {
        try "FILE_CONTENT_NEVER_STORE_7f3a".write(to: root.appendingPathComponent("a.txt"),
                                                  atomically: true, encoding: .utf8)
        let recoveryURL = root.appendingPathComponent("recovery.json")
        let recovery = AgentTaskRecoveryStore(fileURL: recoveryURL)
        AgentMockURLProtocol.requestHandler = { [weak self] _ in
            let count = Self.requestCount.increment()
            if count == 1 {
                let sse = try self!.toolCallSSE(callID: "call_recovery",
                                                toolName: "read_file",
                                                argumentsJSON: #"{"path":"a.txt"}"#)
                    + self!.stopSSE("tool_calls") + "data: [DONE]\n\n"
                return try self!.sseResponse(sse)
            }
            let sse = try self!.textSSE("done", finishReason: "stop") + "data: [DONE]\n\n"
            return try self!.sseResponse(sse)
        }
        let done = expectation(description: "finished")
        let orchestrator = AgentOrchestrator(client: makeMockClient(),
                                             profile: makeProfile(),
                                             apiKey: nil,
                                             workingDirectory: root,
                                             registry: try AgentToolRegistry.withBuiltins(policy: policy),
                                             approvalHandler: nil,
                                             recoveryStore: recovery) { event in
            if case .finished = event { done.fulfill() }
        }
        orchestrator.start(userText: "Read public file")
        wait(for: [done], timeout: 10)

        let records = recovery.all()
        let task = try XCTUnwrap(records.first)
        XCTAssertEqual(task.goal, "Read public file")
        XCTAssertEqual(task.status, .completed)
        XCTAssertEqual(task.tools.first?.toolName, "read_file")
        XCTAssertEqual(task.tools.first?.outcome, "success")
        let json = try XCTUnwrap(String(data: Data(contentsOf: recoveryURL), encoding: .utf8))
        XCTAssertFalse(json.contains("FILE_CONTENT_NEVER_STORE_7f3a"))
        XCTAssertFalse(json.contains("a.txt"))
        XCTAssertFalse(json.contains("argumentsJSON"))
    }
}

// MARK: - 辅助

private final class RequestCounter {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func reset() {
        lock.lock()
        value = 0
        lock.unlock()
    }
}

private extension Result {
    func asFailure() -> Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
