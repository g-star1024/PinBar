import XCTest
import Network
@testable import PinBar

private final class CommandSandboxApprovalRecorder: AgentApprovalHandling {
    private(set) var requests: [AgentApprovalRequest] = []

    func requestApproval(_ request: AgentApprovalRequest,
                         completion: @escaping (AgentApprovalDecision) -> Void) {
        requests.append(request)
        completion(.approved)
    }
}

final class CommandSandboxTests: XCTestCase {
    private var baseURL: URL!
    private var rootURL: URL!
    private var policy: AgentPathPolicy!

    override func setUpWithError() throws {
        baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarCommandSandbox-\(UUID().uuidString)", isDirectory: true)
        rootURL = baseURL.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        policy = AgentPathPolicy(rootDirectory: rootURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: baseURL)
        baseURL = nil
        rootURL = nil
        policy = nil
    }

    func testCompatibleModeDoesNotRequireSandboxExec() throws {
        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .compatible,
                            sandboxExecutablePath: baseURL.appendingPathComponent("missing").path)

        let result = try runCommand("echo COMPATIBLE_OK", tool: tool, approval: recorder)
        let output = try result.get()
        XCTAssertTrue(output.contains("COMPATIBLE_OK"))
        XCTAssertEqual(recorder.requests.count, 1)
    }

    func testMissingSandboxExecFailsBeforeApprovalAndDoesNotRunCommand() throws {
        let missingPath = baseURL.appendingPathComponent("missing-sandbox-exec").path
        let marker = rootURL.appendingPathComponent("must-not-exist.txt")
        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .workspaceIsolated, sandboxExecutablePath: missingPath)

        let result = try runCommand("mkdir -p '\(rootURL.path)' && touch '\(marker.path)'",
                                    tool: tool,
                                    approval: recorder)

        guard case .failure(let error) = result,
              case .commandLaunchFailed(let message) = error else {
            return XCTFail("expected commandLaunchFailed, got \(result)")
        }
        XCTAssertTrue(message.contains("sandbox-exec"))
        XCTAssertEqual(recorder.requests.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testWorkspaceIsolatedAllowsWritesAndScopesHomeAndTmp() throws {
        try requireSandboxExec()
        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .workspaceIsolated)
        let command = "printf 'workspace-write-ok' > output.txt && /bin/cat output.txt; "
            + "printf '\\nHOME=%s\\nTMPDIR=%s\\n' \"$HOME\" \"$TMPDIR\"; pwd"

        let result = try runCommand(command, tool: tool, approval: recorder, timeout: 20)
        let output = try result.get()
        let canonicalRoot = AgentCommandSandbox.canonicalRootURL(policy.rootURL).path

        XCTAssertTrue(output.contains("workspace-write-ok"), output)
        XCTAssertTrue(output.contains("HOME=\(canonicalRoot)"), output)
        XCTAssertTrue(output.contains("TMPDIR=\(canonicalRoot)"), output)
        XCTAssertTrue(output.contains(canonicalRoot), output)

        let written = try String(contentsOf: rootURL.appendingPathComponent("output.txt"), encoding: .utf8)
        XCTAssertEqual(written, "workspace-write-ok")
        XCTAssertEqual(recorder.requests.count, 1)
        guard case .runCommand(let approvedCommand, let workingDirectory) = recorder.requests[0].kind else {
            return XCTFail("expected runCommand approval")
        }
        XCTAssertEqual(approvedCommand, command)
        XCTAssertEqual(workingDirectory, policy.rootPath)
    }

    func testWorkspaceIsolatedDeniesReadingOutsideSyntheticSecret() throws {
        try requireSandboxExec()
        let secret = "SYNTHETIC_SANDBOX_TEST_SECRET_\(UUID().uuidString)"
        let outsideSecret = baseURL.appendingPathComponent("outside-secret.txt")
        // 只写入并读取测试自行创建的临时秘密，不接触任何真实凭据。
        try secret.write(to: outsideSecret, atomically: true, encoding: .utf8)

        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .workspaceIsolated)
        let command = "if /bin/cat \(shellQuoted(outsideSecret.path)) >/dev/null 2>&1; "
            + "then echo OUTSIDE_READ_ALLOWED; else echo OUTSIDE_READ_DENIED; fi"

        let result = try runCommand(command, tool: tool, approval: recorder, timeout: 20)
        let output = try result.get()
        XCTAssertTrue(output.contains("OUTSIDE_READ_DENIED"), output)
        XCTAssertFalse(output.contains("OUTSIDE_READ_ALLOWED"), output)
        XCTAssertFalse(output.contains(secret), output)
        XCTAssertEqual(try String(contentsOf: outsideSecret, encoding: .utf8), secret)
    }

    func testWorkspaceIsolatedDeniesWritingOutsideWorkspace() throws {
        try requireSandboxExec()
        let outsideFile = baseURL.appendingPathComponent("outside-write-\(UUID().uuidString).txt")
        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .workspaceIsolated)
        let command = "if printf 'blocked' > \(shellQuoted(outsideFile.path)) 2>/dev/null; "
            + "then echo OUTSIDE_WRITE_ALLOWED; else echo OUTSIDE_WRITE_DENIED; fi"

        let result = try runCommand(command, tool: tool, approval: recorder, timeout: 20)
        let output = try result.get()
        XCTAssertTrue(output.contains("OUTSIDE_WRITE_DENIED"), output)
        XCTAssertFalse(output.contains("OUTSIDE_WRITE_ALLOWED"), output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    func testWorkspaceIsolatedTimeoutStillFinishesWithTimeoutError() throws {
        try requireSandboxExec()
        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .workspaceIsolated, timeout: 1)

        let started = Date()
        let result = try runCommand("sleep 5", tool: tool, approval: recorder, timeout: 10)

        XCTAssertEqual(try result.asFailure(), .commandTimedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testWorkspaceIsolatedCancellationStillFinishesWithCancelledError() throws {
        try requireSandboxExec()
        let recorder = CommandSandboxApprovalRecorder()
        let tool = makeTool(mode: .workspaceIsolated)

        let started = Date()
        let result = try runCommand("sleep 5",
                                    tool: tool,
                                    approval: recorder,
                                    timeout: 10,
                                    cancelAfter: 0.3)

        XCTAssertEqual(try result.asFailure(), .commandCancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testWorkspaceIsolatedDeniesLoopbackNetworkWithoutReachingListener() throws {
        try requireSandboxExec()
        let server = try LoopbackHTTPFixture()
        defer { server.stop() }

        let command = "if /usr/bin/curl --noproxy '*' --max-time 3 -fsS "
            + "http://127.0.0.1:\(server.port)/ >/dev/null 2>&1; "
            + "then echo NETWORK_ALLOWED; else echo NETWORK_DENIED; fi"

        let compatibleRecorder = CommandSandboxApprovalRecorder()
        let compatible = try runCommand(
            command,
            tool: makeTool(mode: .compatible),
            approval: compatibleRecorder,
            timeout: 20
        )
        XCTAssertTrue(try compatible.get().contains("NETWORK_ALLOWED"))
        XCTAssertEqual(server.acceptedConnectionCount, 1)

        let isolatedRecorder = CommandSandboxApprovalRecorder()
        let isolated = try runCommand(
            command,
            tool: makeTool(mode: .workspaceIsolated),
            approval: isolatedRecorder,
            timeout: 20
        )
        let output = try isolated.get()
        XCTAssertTrue(output.contains("NETWORK_DENIED"), output)
        XCTAssertFalse(output.contains("NETWORK_ALLOWED"), output)
        XCTAssertEqual(server.acceptedConnectionCount, 1)
        XCTAssertEqual(isolatedRecorder.requests.first?.warnings.first,
                        LT("Agent", "approval.warn.command_sandboxed"))
    }

    func testSandboxSettingDefaultsToIsolatedAndPersistsExplicitOptOut() throws {
        let suiteName = "PinBarCommandSandboxSetting-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(AgentCommandSandboxSetting.isEnabled(defaults: defaults))
        XCTAssertEqual(AgentCommandSandboxSetting.mode(defaults: defaults), .workspaceIsolated)
        AgentCommandSandboxSetting.setEnabled(false, defaults: defaults)
        XCTAssertFalse(AgentCommandSandboxSetting.isEnabled(defaults: defaults))
        XCTAssertEqual(AgentCommandSandboxSetting.mode(defaults: defaults), .compatible)
    }

    // MARK: - Helpers

    private func makeTool(mode: AgentCommandExecutionMode,
                          sandboxExecutablePath: String = AgentCommandSandbox.defaultExecutablePath,
                          timeout: TimeInterval = AgentRunCommandTool.defaultTimeout) -> AgentRunCommandTool {
        AgentRunCommandTool(policy: policy,
                            timeout: timeout,
                            executionMode: mode,
                            sandboxExecutablePath: sandboxExecutablePath)
    }

    private func runCommand(_ command: String,
                            tool: AgentRunCommandTool,
                            approval: CommandSandboxApprovalRecorder,
                            timeout: TimeInterval = 10,
                            cancelAfter: TimeInterval? = nil) throws -> Result<String, AgentToolError> {
        let arguments = try JSONSerialization.data(withJSONObject: ["command": command])
        let argumentsJSON = String(decoding: arguments, as: UTF8.self)
        let context = AgentToolContext(policy: policy, approval: approval)
        let done = expectation(description: "run_command finished")
        var result: Result<String, AgentToolError>?

        let handle = tool.execute(argumentsJSON: argumentsJSON, context: context) { outcome in
            result = outcome
            done.fulfill()
        }
        if let cancelAfter {
            DispatchQueue.global().asyncAfter(deadline: .now() + cancelAfter) {
                handle?.cancel()
            }
        }
        wait(for: [done], timeout: timeout)
        return try XCTUnwrap(result)
    }

    private func requireSandboxExec() throws {
        try XCTSkipIf(
            !FileManager.default.isExecutableFile(atPath: AgentCommandSandbox.defaultExecutablePath),
            "sandbox-exec is unavailable on this system"
        )
    }

    private func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

private final class LoopbackHTTPFixture {
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "PinBar.LoopbackHTTPFixture")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var acceptedConnections = 0

    var acceptedConnectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return acceptedConnections
    }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        var startupError: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ready.signal()
            case .failed(let error):
                startupError = error
                ready.signal()
            default:
                break
            }
        }
        let fixtureQueue = queue
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection, on: fixtureQueue)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success else {
            listener.cancel()
            throw NSError(domain: "LoopbackHTTPFixture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "listener did not become ready"])
        }
        if let startupError {
            listener.cancel()
            throw startupError
        }
        guard listener.port?.rawValue != nil else {
            listener.cancel()
            throw NSError(domain: "LoopbackHTTPFixture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "listener has no port"])
        }
    }

    func stop() {
        listener.cancel()
        lock.lock()
        let active = connections
        connections.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection, on queue: DispatchQueue) {
        lock.lock()
        acceptedConnections += 1
        connections.append(connection)
        lock.unlock()

        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
            guard let data, !data.isEmpty, error == nil else {
                connection.cancel()
                return
            }
            let response = Data(
                "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK".utf8
            )
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}

private extension Result where Success == String, Failure == AgentToolError {
    func asFailure() throws -> AgentToolError {
        switch self {
        case .success(let output):
            throw NSError(domain: "CommandSandboxTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "expected failure, got \(output)"
            ])
        case .failure(let error):
            return error
        }
    }
}
