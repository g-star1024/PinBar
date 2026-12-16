import XCTest
import Darwin
@testable import PinBar

final class MCPTests: XCTestCase {
    override func setUpWithError() throws {
        MCPHTTPURLProtocolMock.reset()
    }

    override func tearDownWithError() throws {
        MCPHTTPURLProtocolMock.reset()
    }

    // MARK: - 分帧（MCPFrameBuffer）

    func testFrameBufferSplitsNewlineFramesAcrossChunksAndToleratesEOFPartial() throws {
        var buffer = MCPFrameBuffer(maxFrameSize: 1024)

        var frames = try buffer.append(Data("line1\npar".utf8))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(String(decoding: frames[0], as: UTF8.self), "line1")

        XCTAssertTrue(try buffer.append(Data("tial".utf8)).isEmpty)

        frames = try buffer.append(Data("\r\nlast".utf8))
        XCTAssertEqual(frames.map { String(decoding: $0, as: UTF8.self) }, ["partial"])

        XCTAssertEqual(buffer.finish().map { String(decoding: $0, as: UTF8.self) }, "last")
        XCTAssertNil(buffer.finish())
    }

    func testFrameBufferRejectsOversizedFrames() {
        var buffer = MCPFrameBuffer(maxFrameSize: 8)
        XCTAssertThrowsError(try buffer.append(Data("abcdefghi".utf8))) { error in
            XCTAssertEqual(error as? MCPError, .framingError)
        }

        var completeBuffer = MCPFrameBuffer(maxFrameSize: 8)
        XCTAssertThrowsError(try completeBuffer.append(Data("123456789\nok\n".utf8))) { error in
            XCTAssertEqual(error as? MCPError, .framingError)
        }
    }

    // MARK: - 编码（MCPJSONRPC）

    func testJSONRPCEnvelopeEncodingDistinguishesRequestsAndNotifications() throws {
        let request = try MCPJSONRPC.requestEnvelope(id: 7, method: "tools/list", params: ["cursor": "c1"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        XCTAssertEqual(object["jsonrpc"] as? String, "2.0")
        XCTAssertEqual((object["id"] as? NSNumber)?.int64Value, 7)
        XCTAssertEqual(object["method"] as? String, "tools/list")
        XCTAssertEqual((object["params"] as? [String: Any])?["cursor"] as? String, "c1")

        let notification = try MCPJSONRPC.notificationEnvelope(method: "notifications/initialized", params: nil)
        let notificationObject = try XCTUnwrap(JSONSerialization.jsonObject(with: notification) as? [String: Any])
        XCTAssertNil(notificationObject["id"])
        XCTAssertNil(notificationObject["params"])
        XCTAssertEqual(notificationObject["jsonrpc"] as? String, "2.0")
    }

    func testResultObjectParsesResultsAndMapsJSONRPCErrors() throws {
        let ok = Self.envelope(["jsonrpc": "2.0", "id": 1, "result": ["tools": []]])
        let result = try MCPJSONRPC.resultObject(from: ok)
        XCTAssertNotNil(result["tools"] as? [Any])

        let failed = Self.envelope(["jsonrpc": "2.0", "id": 1, "error": ["code": -32000, "message": "boom"]])
        XCTAssertThrowsError(try MCPJSONRPC.resultObject(from: failed)) { error in
            XCTAssertEqual(error as? MCPError, .protocolError(code: -32000))
        }

        XCTAssertThrowsError(try MCPJSONRPC.resultObject(from: Data("not json".utf8))) { error in
            XCTAssertEqual(error as? MCPError, .invalidResponse)
        }

        let missingResult = Self.envelope(["jsonrpc": "2.0", "id": 1])
        XCTAssertThrowsError(try MCPJSONRPC.resultObject(from: missingResult)) { error in
            XCTAssertEqual(error as? MCPError, .invalidResponse)
        }
    }

    // MARK: - 伪传输：握手 / tools:list 分页 / tools:call

    func testClientHandshakeListToolsPaginationAndCallTool() throws {
        let transport = FakeMCPTransport()
        transport.handler = { MCPTests.fakeServerResponse(for: $0) }
        let client = MCPClient(serverLabel: "fake",
                               transport: transport,
                               requestTimeout: 2,
                               toolCallTimeout: 2)

        try client.connect()
        XCTAssertEqual(client.negotiatedProtocolVersion, "2025-06-18")
        XCTAssertEqual(client.remoteServerName, "fake-server")

        let tools = try client.listTools()
        XCTAssertEqual(tools.map(\.name), ["alpha", "beta", "gamma"])
        XCTAssertEqual(tools[0].inputSchemaJSON, "{\"properties\":{},\"type\":\"object\"}")
        XCTAssertNil(tools[1].inputSchemaJSON)

        let call = try client.callTool("alpha", argumentsJSON: "{\"q\":\"pinbar\"}")
        XCTAssertEqual(call.text, "echo:pinbar")
        XCTAssertFalse(call.isError)

        let joined = try client.callTool("alpha", argumentsJSON: "{\"q\":\"multi\"}")
        XCTAssertEqual(joined.text, "one\n\ntwo")

        // 请求 id 单调递增：initialize(1) → tools/list(2,3) → tools/call(4,5)。
        let ids = transport.sentMessages.compactMap { MCPJSONRPC.requestID(of: $0) }
        XCTAssertEqual(ids, [1, 2, 3, 4, 5])

        // initialized 通知没有 id。
        let notifications = transport.sentMessages.filter { MCPJSONRPC.requestID(of: $0) == nil }
        XCTAssertEqual(notifications.count, 1)
        XCTAssertEqual(MCPJSONRPC.method(of: notifications[0]), "notifications/initialized")

        client.close()
    }

    func testClientTimesOutWhenServerDoesNotRespond() throws {
        let transport = FakeMCPTransport()
        transport.handler = { _ in nil }
        let client = MCPClient(serverLabel: "fake",
                               transport: transport,
                               requestTimeout: 0.2,
                               toolCallTimeout: 0.2)
        XCTAssertThrowsError(try client.connect()) { error in
            XCTAssertEqual(error as? MCPError, .timedOut)
        }
        client.close()
    }

    func testClientSurfacesJSONRPCProtocolErrors() throws {
        let transport = FakeMCPTransport()
        transport.handler = { envelope in
            guard let object = (try? JSONSerialization.jsonObject(with: envelope)) as? [String: Any],
                  let method = object["method"] as? String else { return nil }
            let id = (object["id"] as? NSNumber)?.int64Value
            if method == "initialize" {
                return MCPTests.resultEnvelope(id: id, result: MCPTests.initializeResult)
            }
            if method == "tools/call" {
                return MCPTests.errorEnvelope(id: id, code: -32000)
            }
            return nil
        }
        let client = MCPClient(serverLabel: "fake",
                               transport: transport,
                               requestTimeout: 2,
                               toolCallTimeout: 2)
        try client.connect()
        XCTAssertThrowsError(try client.callTool("anything", argumentsJSON: "{}")) { error in
            XCTAssertEqual(error as? MCPError, .protocolError(code: -32000))
        }
        client.close()
    }

    // MARK: - 前缀与冲突（MCPToolCatalog）

    func testToolExposureNamesHandlePrefixConflictsSanitizingAndLength() {
        let serverA = MCPServerConfig(id: UUID(), name: "Team Alpha", transport: .stdio, command: "/bin/true")
        let serverB = MCPServerConfig(id: UUID(), name: "Team Alpha", transport: .stdio, command: "/bin/true")
        let serverCID = UUID()
        let serverC = MCPServerConfig(id: serverCID, name: "custom", transport: .stdio, command: "/bin/true",
                                      toolPrefix: "weather")

        let duplicated: [MCPTool] = [
            MCPTool(name: "search_web", description: "s", inputSchemaJSON: nil),
            MCPTool(name: "search_web", description: "s2", inputSchemaJSON: nil),
            MCPTool(name: "Weird Name/中文!", description: nil, inputSchemaJSON: nil),
            MCPTool(name: String(repeating: "t", count: 80), description: nil, inputSchemaJSON: nil)
        ]

        let (definitions, directory) = MCPToolCatalog.buildCatalog(
            servers: [serverA, serverB, serverC],
            toolsByServerID: [serverA.id: duplicated,
                              serverB.id: duplicated,
                              serverCID: [MCPTool(name: "search_web", description: "w", inputSchemaJSON: nil)]]
        )

        XCTAssertEqual(definitions.count, 9)
        XCTAssertEqual(Set(definitions.map(\.name)).count, 9, "暴露名必须全部唯一")
        for definition in definitions {
            XCTAssertTrue(definition.name.range(of: MCPToolCatalog.toolNamePattern,
                                                options: .regularExpression) != nil,
                          "暴露名不符合白名单: \(definition.name)")
            XCTAssertLessThanOrEqual(definition.name.count, MCPToolCatalog.maxNameLength)
        }

        // 同名服务器的同名工具得到不同暴露名。
        let searchNames = definitions
            .filter { $0.name != "weather_search_web" && directory[$0.name]?.toolName == "search_web" }
            .map(\.name)
        XCTAssertEqual(searchNames.count, 4) // 两个服务器 × 同服务器内重复一次
        XCTAssertEqual(Set(searchNames).count, 4)

        // 自定义前缀直接生效。
        XCTAssertEqual(directory["weather_search_web"]?.serverID, serverCID)

        // 超长工具名被截断并保留后缀消歧。
        let longToolName = String(repeating: "t", count: 80)
        let longNames = definitions.filter { directory[$0.name]?.toolName == longToolName }.map(\.name)
        XCTAssertEqual(longNames.count, 2)
        XCTAssertTrue(longNames.allSatisfy {
            $0.count <= MCPToolCatalog.maxNameLength
                && $0.range(of: MCPToolCatalog.toolNamePattern, options: .regularExpression) != nil
        })

        // 前缀清洗规则。
        XCTAssertEqual(MCPToolCatalog.exposurePrefix(
            for: MCPServerConfig(name: "My Server!", transport: .stdio, command: "x")), "My_Server_")
        XCTAssertEqual(MCPToolCatalog.exposurePrefix(
            for: MCPServerConfig(name: "x", transport: .stdio, command: "x", toolPrefix: "  custom prefix  ")),
            "custom_prefix")
        XCTAssertEqual(MCPToolCatalog.exposurePrefix(
            for: MCPServerConfig(name: "x", transport: .stdio, command: "x", toolPrefix: "   ")), "x")
        XCTAssertEqual(MCPToolCatalog.exposurePrefix(
            for: MCPServerConfig(name: "x", transport: .stdio, command: "x",
                                 toolPrefix: String(repeating: "p", count: 40))),
            String(repeating: "p", count: MCPToolCatalog.maxPrefixLength))

        // 未启用的服务器不进目录。
        let disabled = MCPServerConfig(id: UUID(), name: "off", transport: .stdio, command: "x", enabled: false)
        let (emptyDefinitions, emptyDirectory) = MCPToolCatalog.buildCatalog(
            servers: [disabled],
            toolsByServerID: [disabled.id: [MCPTool(name: "t", description: nil, inputSchemaJSON: nil)]]
        )
        XCTAssertTrue(emptyDefinitions.isEmpty)
        XCTAssertTrue(emptyDirectory.isEmpty)
    }

    // MARK: - Streamable HTTP：session header / Accept / 202 / SSE

    func testStreamableHTTPCapturesSessionHeaderAndSendsProtocolHeaders() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://mcp.example.com/rpc"))
        let transport = MCPStreamableHTTPTransport(endpoint: endpoint, session: Self.makeMockSession())

        MCPHTTPURLProtocolMock.handler = { request in
            if MCPHTTPURLProtocolMock.method(of: request) == "initialize" {
                let response = HTTPURLResponse(url: endpoint,
                                               statusCode: 200,
                                               httpVersion: nil,
                                               headerFields: [
                                                  "Content-Type": "application/json",
                                                  "Mcp-Session-Id": "session-42"
                                               ])!
                let body = MCPTests.envelope([
                    "jsonrpc": "2.0",
                    "id": 1,
                    "result": ["protocolVersion": "2025-06-18", "serverInfo": ["name": "http", "version": "1"]]
                ])
                return (response, body)
            }
            let response = HTTPURLResponse(url: endpoint,
                                           statusCode: 200,
                                           httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            let body = MCPTests.envelope(["jsonrpc": "2.0", "id": 2, "result": ["tools": []]])
            return (response, body)
        }

        transport.didNegotiateProtocolVersion("2025-06-18")
        try transport.send(try MCPJSONRPC.requestEnvelope(id: 1, method: "initialize", params: nil))
        let firstFrame = try transport.receiveMessage()
        let firstObject = try XCTUnwrap(JSONSerialization.jsonObject(with: firstFrame) as? [String: Any])
        XCTAssertNotNil(firstObject["result"])
        XCTAssertNil(header("Mcp-Session-Id", in: MCPHTTPURLProtocolMock.recordedHeaders[0]),
                     "initialize 请求尚无会话 id")
        XCTAssertEqual(transport.currentSessionID, "session-42")

        try transport.send(try MCPJSONRPC.requestEnvelope(id: 2, method: "tools/list", params: nil))
        _ = try transport.receiveMessage()

        XCTAssertEqual(MCPHTTPURLProtocolMock.recordedMethods, ["initialize", "tools/list"])
        let followUpHeaders = MCPHTTPURLProtocolMock.recordedHeaders[1]
        XCTAssertEqual(header("Mcp-Session-Id", in: followUpHeaders), "session-42")
        XCTAssertEqual(header("MCP-Protocol-Version", in: followUpHeaders), "2025-06-18")
        XCTAssertEqual(header("Accept", in: followUpHeaders), "application/json, text/event-stream")
        XCTAssertEqual(header("Content-Type", in: followUpHeaders), "application/json")

        transport.close()
    }

    func testStreamableHTTPHandles202NotificationAndSSEFrames() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://mcp.example.com/rpc"))
        let transport = MCPStreamableHTTPTransport(endpoint: endpoint, session: Self.makeMockSession())

        MCPHTTPURLProtocolMock.handler = { request in
            if MCPHTTPURLProtocolMock.method(of: request) == "notifications/initialized" {
                let response = HTTPURLResponse(url: endpoint,
                                               statusCode: 202,
                                               httpVersion: nil,
                                               headerFields: nil)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: endpoint,
                                           statusCode: 200,
                                           httpVersion: nil,
                                           headerFields: ["Content-Type": "text/event-stream"])!
            let sse = "event: message\r\n"
                + "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{}}\r\n"
                + "\r\n"
                + "data: {\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"tools\":[{\"name\":\"alpha\"}]}}\r\n"
                + "\r\n"
            return (response, Data(sse.utf8))
        }

        // 202 通知不产生帧：随后请求的响应能被按序消费。
        try transport.send(try MCPJSONRPC.notificationEnvelope(method: "notifications/initialized", params: nil))
        try transport.send(try MCPJSONRPC.requestEnvelope(id: 5, method: "tools/list", params: nil))

        let firstFrame = try transport.receiveMessage()
        XCTAssertEqual(MCPJSONRPC.method(of: firstFrame), "notifications/progress")

        let secondFrame = try transport.receiveMessage()
        let secondObject = try XCTUnwrap(JSONSerialization.jsonObject(with: secondFrame) as? [String: Any])
        XCTAssertEqual((secondObject["id"] as? NSNumber)?.int64Value, 5)

        XCTAssertEqual(MCPHTTPURLProtocolMock.recordedHeaders.count, 2)
        transport.close()
    }

    func testStdioCloseKillsSIGTERMIgnoringHelperAndChildProcessGroup() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarMCPProcessGroup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("pids.txt")
        let script = directory.appendingPathComponent("helper.sh")
        let contents = """
        #!/bin/bash
        trap '' TERM
        sleep 60 &
        child_pid=$!
        printf '%s %s\\n' "$$" "$child_pid" > "$1"
        wait
        """
        try contents.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let config = MCPServerConfig(name: "stubborn", transport: .stdio,
                                    command: script.path, arguments: [pidFile.path])
        let transport = MCPStdioTransport(config: config)
        try transport.connect()
        let deadline = Date().addingTimeInterval(5)
        var pidText = ""
        while Date() < deadline {
            pidText = (try? String(contentsOf: pidFile)) ?? ""
            if !pidText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let pids = pidText.split(whereSeparator: { $0.isWhitespace })
            .compactMap { pid_t($0) }
        XCTAssertEqual(pids.count, 2, "PID 文件内容：\(pidText)")
        let parentPID = try XCTUnwrap(pids.first)
        let childPID = try XCTUnwrap(pids.last)
        XCTAssertNotEqual(parentPID, getpid())

        let start = Date()
        transport.close()
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        for pid in [parentPID, childPID] {
            // kill(pid, 0) == ESRCH 表示已退出；僵尸由 launchd/测试宿主回收前也可能
            // 短暂存在，因此同时接受 ESRCH 与已变成僵尸的状态。
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == 0 {
                XCTAssertEqual(kill(pid, 0), -1)
                XCTAssertEqual(errno, ESRCH, "进程 \(pid) 在 close 后仍存在")
            }
        }
    }

    func testStdioCloseKillsChildAfterParentExitsEarly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarMCPOrphanGroup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("child.pid")
        let script = directory.appendingPathComponent("parent.sh")
        // 父进程立即退出；子进程忽略 TERM 并保留同一个进程组。close()
        // 仍必须按负 PGID 升级 SIGKILL，不能因 waitpid 已回收父进程而跳过。
        let contents = """
        #!/bin/bash
        sleep 60 &
        child=$!
        printf '%s\\n' "$child" > "$1"
        disown "$child" 2>/dev/null || true
        exit 0
        """
        try contents.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let config = MCPServerConfig(name: "early-exit", transport: .stdio,
                                    command: script.path, arguments: [pidFile.path])
        let transport = MCPStdioTransport(config: config)
        try transport.connect()
        let deadline = Date().addingTimeInterval(5)
        var text = ""
        while Date() < deadline {
            text = (try? String(contentsOf: pidFile, encoding: .utf8)) ?? ""
            if pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let childPID = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                                     "PID 文件尚未完整写入：\(text)")
        Thread.sleep(forTimeInterval: 0.15)
        transport.close()
        var status: Int32 = 0
        let result = waitpid(childPID, &status, WNOHANG)
        if result == 0 {
            XCTAssertEqual(kill(childPID, 0), -1, "父进程提前退出后，子进程仍残留")
            XCTAssertEqual(errno, ESRCH)
        }
    }

    // MARK: - MCPManager（伪客户端工厂）

    func testManagerBuildsToolCatalogExecutesAndCleansUp() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarMCPManagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let alphaID = UUID()
        let betaID = UUID()
        let servers = [
            MCPServerConfig(id: alphaID, name: "Alpha", transport: .stdio, command: "/bin/true"),
            MCPServerConfig(id: betaID, name: "Beta", transport: .stdio, command: "/bin/true")
        ]

        let store = MCPConfigStore(directoryURL: temporaryDirectory)
        let manager = MCPManager(store: store) { config in
            let transport = FakeMCPTransport()
            transport.handler = { MCPTests.fakeServerResponse(for: $0) }
            return MCPClient(serverLabel: config.name,
                             transport: transport,
                             requestTimeout: 2,
                             toolCallTimeout: 2)
        }

        try manager.save(servers)
        XCTAssertEqual(try manager.loadServers().map(\.id), [alphaID, betaID])
        XCTAssertEqual(try manager.enabledServers().count, 2)

        try manager.connect(id: alphaID)
        try manager.connect(id: betaID)
        XCTAssertTrue(manager.isConnected(id: alphaID))

        let definitions = try manager.allToolDefinitions()
        XCTAssertEqual(Set(definitions.map(\.name)),
                       ["Alpha_alpha", "Alpha_beta", "Alpha_gamma",
                        "Beta_alpha", "Beta_beta", "Beta_gamma"])
        for definition in definitions {
            XCTAssertTrue(definition.name.range(of: MCPToolCatalog.toolNamePattern,
                                                options: .regularExpression) != nil)
        }

        XCTAssertEqual(try manager.executeTool(exposedName: "Alpha_alpha", argumentsJSON: "{}"), "pong")
        XCTAssertEqual(try manager.executeTool(exposedName: "Alpha_alpha", argumentsJSON: ""), "pong")
        XCTAssertThrowsError(try manager.executeTool(exposedName: "Alpha_alpha", argumentsJSON: "[1]")) { error in
            XCTAssertEqual(error as? MCPError, .invalidArguments)
        }
        XCTAssertThrowsError(try manager.executeTool(exposedName: "Alpha_gamma", argumentsJSON: "{}")) { error in
            XCTAssertEqual(error as? MCPError, .toolCallFailed(server: "Alpha", tool: "gamma"))
        }
        XCTAssertThrowsError(try manager.executeTool(exposedName: "missing_tool", argumentsJSON: "{}")) { error in
            XCTAssertEqual(error as? MCPError, .toolNotFound("missing_tool"))
        }

        // disable：持久化 + 断开 + 工具目录收敛。
        try manager.disable(id: alphaID)
        XCTAssertFalse(manager.isConnected(id: alphaID))
        XCTAssertEqual(Set(try manager.allToolDefinitions().map(\.name)),
                       ["Beta_alpha", "Beta_beta", "Beta_gamma"])
        XCTAssertThrowsError(try manager.executeTool(exposedName: "Alpha_alpha", argumentsJSON: "{}")) { error in
            XCTAssertEqual(error as? MCPError, .toolNotFound("Alpha_alpha"))
        }

        // 配置已持久化到磁盘（disable 生效）。
        let persisted = try MCPConfigStore(directoryURL: temporaryDirectory).load()
        XCTAssertEqual(persisted.first(where: { $0.id == alphaID })?.enabled, false)

        manager.disconnectAll()
        XCTAssertFalse(manager.isConnected(id: betaID))
        XCTAssertTrue(try manager.allToolDefinitions().isEmpty)
    }


    // MARK: - Task 4: auth config / Keychain / redaction

    func testLegacyMCPConfigDecodesAndExportNeverContainsSecrets() throws {
        let id = UUID()
        let legacy = """
        {
          "version": 1,
          "servers": [{
            "id": "\(id.uuidString)", "name": "Legacy HTTP", "transport": "http",
            "url": "https://mcp.example.com/rpc?tenant=example",
            "enabled": true, "authMode": "bearer", "bearerToken": "bearer-plaintext-secret",
            "headers": {
              "X-Trace": "trace-value",
              "X-API-Key": "header-plaintext-secret"
            },
            "oauth": {"clientID": "client", "clientSecret": "oauth-client-plaintext-secret"}
          }]
        }
        """
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinBarMCPAuthConfig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MCPConfigStore(directoryURL: directory)
        try Data(legacy.utf8).write(to: store.configURL)
        let keychain = InMemoryMCPSecretStore()

        let loaded = try store.load(keychain: keychain)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].auth.mode, .bearer)
        XCTAssertEqual(loaded[0].auth.headers["X-Trace"], "trace-value")
        XCTAssertNil(loaded[0].auth.headers["X-API-Key"])
        XCTAssertTrue(loaded[0].auth.secretHeaderNames.contains("X-API-Key"))
        XCTAssertEqual(try keychain.readString(account: MCPSecretAccount.bearer(id)),
                       "bearer-plaintext-secret")
        XCTAssertEqual(try keychain.readString(account: MCPSecretAccount.header("X-API-Key", serverID: id)),
                       "header-plaintext-secret")
        XCTAssertEqual(try keychain.readString(account: MCPSecretAccount.oauthClientSecret(id)),
                       "oauth-client-plaintext-secret")

        let persisted = try Data(contentsOf: store.configURL)
        let text = String(decoding: persisted, as: UTF8.self)
        for secret in ["bearer-plaintext-secret", "header-plaintext-secret",
                       "oauth-client-plaintext-secret"] {
            XCTAssertFalse(text.contains(secret), "mcp.json 不得保留明文 secret")
        }

        let exported = try store.exportData(loaded)
        let exportedText = String(decoding: exported, as: UTF8.self)
        for secret in ["bearer-plaintext-secret", "header-plaintext-secret",
                       "oauth-client-plaintext-secret"] {
            XCTAssertFalse(exportedText.contains(secret))
        }
        XCTAssertTrue(exportedText.contains("X-Trace"))
        XCTAssertFalse(exportedText.contains("clientSecret"))
        XCTAssertFalse(exportedText.contains("bearerToken"))

        let reimported = try store.importData(exported)
        XCTAssertEqual(reimported, loaded)
    }

    func testExplicitNonStandardSecretNamesAreMigratedAndRedacted() throws {
        let id = UUID()
        let json = """
        {
          "id": "\(id.uuidString)",
          "name": "Explicit secrets",
          "transport": "stdio",
          "command": "npx",
          "environment": {
            "PINBAR_CUSTOM_PROTECTED_VALUE": "custom-env-secret",
            "SAFE_PATH": "/usr/bin"
          },
          "secretEnvironmentKeys": ["PINBAR_CUSTOM_PROTECTED_VALUE"],
          "url": "",
          "auth": {
            "mode": "custom-headers",
            "headers": {
              "X-Internal-Credential": "custom-header-secret",
              "X-Trace": "trace-safe"
            },
            "secretHeaderNames": ["X-Internal-Credential"]
          }
        }
        """
        let config = try JSONDecoder().decode(MCPServerConfig.self, from: Data(json.utf8))
        XCTAssertNil(config.environment["PINBAR_CUSTOM_PROTECTED_VALUE"])
        XCTAssertEqual(config.environment["SAFE_PATH"], "/usr/bin")
        XCTAssertEqual(config.pendingEnvironmentSecrets["PINBAR_CUSTOM_PROTECTED_VALUE"], "custom-env-secret")
        XCTAssertNil(config.auth.headers["X-Internal-Credential"])
        XCTAssertEqual(config.auth.headers["X-Trace"], "trace-safe")
        XCTAssertEqual(config.auth.pendingSecrets[MCPLegacySecretKey.header("X-Internal-Credential")],
                       "custom-header-secret")

        let exported = config.sanitizedForExport()
        let data = try JSONEncoder().encode(exported)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("custom-env-secret"))
        XCTAssertFalse(text.contains("custom-header-secret"))
        XCTAssertTrue(text.contains("SAFE_PATH"))
        XCTAssertTrue(text.contains("X-Trace"))
    }

    func testMCPConfigRejectsPlaintextSensitiveHeaderAndInvalidCRLF() throws {
        var config = MCPServerConfig(name: "http", transport: .streamableHTTP,
                                     url: "https://example.com/mcp")
        config.auth = MCPAuthConfiguration(mode: .customHeaders,
                                           headers: ["Authorization": "Bearer should-not-persist"])
        XCTAssertThrowsError(try config.validate()) { error in
            XCTAssertEqual(error as? MCPError, .secretHeaderMustUseKeychain("Authorization"))
        }
        let injection = "ok" + String([Character(UnicodeScalar(13)), Character(UnicodeScalar(10))]) + "Injected: yes"
        config.auth = MCPAuthConfiguration(mode: .customHeaders,
                                           headers: ["X-Test": injection])
        XCTAssertEqual(config.auth.headers["X-Test"]?.utf8.contains(13), true)
        XCTAssertEqual(config.auth.headers["X-Test"]?.utf8.contains(10), true)
        XCTAssertThrowsError(try config.validate()) { error in
            XCTAssertEqual(error as? MCPError, .invalidAuthConfiguration)
        }
        config.auth = MCPAuthConfiguration()
        config.url = "https://example.com/mcp?access_token=query-secret"
        XCTAssertThrowsError(try config.validate()) { error in
            XCTAssertEqual(error as? MCPError, .invalidURL)
        }
        let stdio = MCPServerConfig(name: "github", transport: .stdio, command: "npx",
                                    environment: ["GITHUB_TOKEN": "stdio-secret", "PATH": "/usr/bin"])
        XCTAssertThrowsError(try stdio.validate()) { error in
            XCTAssertEqual(error as? MCPError, .secretEnvironmentNotSupported("GITHUB_TOKEN"))
        }
        let safeStdio = stdio.sanitizedForExport()
        XCTAssertNil(safeStdio.environment["GITHUB_TOKEN"])
        XCTAssertEqual(safeStdio.environment["PATH"], "/usr/bin")
    }

    func testKeychainLifecycleAndClearServerSecrets() throws {
        let keychain = InMemoryMCPSecretStore()
        let credentials = MCPAuthCredentialStore(keychain: keychain)
        let id = UUID()
        var config = MCPServerConfig(id: id, name: "secure", transport: .streamableHTTP,
                                     url: "https://example.com/mcp")
        config.auth = MCPAuthConfiguration(mode: .customHeaders,
                                           secretHeaderNames: ["X-API-Key"])
        try credentials.setBearerToken("first", for: id)
        try credentials.setBearerToken("second", for: id)
        XCTAssertEqual(try credentials.bearerToken(for: id), "second")
        try credentials.setHeaderValue("header-secret", name: "X-API-Key", serverID: id)
        try credentials.setOAuthClientSecret("client-secret", for: id)
        let tokens = MCPOAuthTokenSet(accessToken: "access", refreshToken: "refresh",
                                     expiresAt: Date().addingTimeInterval(3600))
        try credentials.saveOAuthTokens(tokens, for: id)
        XCTAssertEqual(try credentials.oauthTokens(for: id), tokens)

        try credentials.clear(server: config)
        XCTAssertNil(try credentials.bearerToken(for: id))
        XCTAssertNil(try credentials.headerValue(name: "X-API-Key", serverID: id))
        XCTAssertNil(try credentials.oauthClientSecret(for: id))
        XCTAssertNil(try credentials.oauthTokens(for: id))
        // 删除不存在的项必须幂等。
        XCTAssertNoThrow(try credentials.clear(server: config))
    }

    func testBearerAndSecretHeaderAreSentAndMissingSecretBlocksRequest() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://mcp.example.com/rpc"))
        let id = UUID()
        var config = MCPServerConfig(id: id, name: "auth", transport: .streamableHTTP,
                                     url: endpoint.absoluteString)
        config.auth = MCPAuthConfiguration(mode: .bearer,
                                           headers: ["X-Trace": "trace-1"],
                                           secretHeaderNames: ["X-API-Key"])
        let keychain = InMemoryMCPSecretStore()
        let auth = MCPAuthenticator(keychain: keychain)
        try auth.credentials.setBearerToken("bearer-secret", for: id)
        try auth.credentials.setHeaderValue("header-secret", name: "X-API-Key", serverID: id)
        let transport = MCPStreamableHTTPTransport(endpoint: endpoint,
                                                   session: Self.makeMockSession(),
                                                   config: config,
                                                   authenticator: auth)
        MCPHTTPURLProtocolMock.handler = { _ in
            (HTTPURLResponse(url: endpoint, statusCode: 202, httpVersion: nil, headerFields: nil)!, Data())
        }
        try transport.send(Data("{}".utf8))
        let headers = try XCTUnwrap(MCPHTTPURLProtocolMock.recordedHeaders.first)
        XCTAssertEqual(header("Authorization", in: headers), "Bearer bearer-secret")
        XCTAssertEqual(header("X-API-Key", in: headers), "header-secret")
        XCTAssertEqual(header("X-Trace", in: headers), "trace-1")
        transport.close()

        try auth.credentials.setBearerToken(nil, for: id)
        try auth.credentials.setHeaderValue(nil, name: "X-API-Key", serverID: id)
        let missingTransport = MCPStreamableHTTPTransport(endpoint: endpoint,
                                                          config: config,
                                                          authenticator: auth)
        let recordedBeforeMissing = MCPHTTPURLProtocolMock.recordedHeaders.count
        XCTAssertThrowsError(try missingTransport.send(Data("{}".utf8))) { error in
            XCTAssertEqual(error as? MCPError, .missingCredential)
        }
        XCTAssertEqual(MCPHTTPURLProtocolMock.recordedHeaders.count, recordedBeforeMissing,
                       "缺少密钥时不得发出匿名请求")
        missingTransport.close()
    }

    func testMCPErrorAndURLRedactionDoNotEchoSecrets() {
        let secret = "supersecret-value"
        let message = "Bearer \(secret), https://user:pass@example.com/cb?code=\(secret)&state=state-secret"
        let redacted = MCPSecretRedactor.redact(message)
        XCTAssertFalse(redacted.contains(secret))
        XCTAssertFalse(redacted.contains("state-secret"))
        let display = MCPSecretRedactor.displayURL(message)
        XCTAssertFalse(display.contains(secret))
        XCTAssertFalse(display.contains("pass"))
    }

    // MARK: - Task 5: OAuth PKCE / callback / refresh

    func testPKCES256AndCallbackStateValidation() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(MCPOAuthPKCE.codeChallenge(for: verifier),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let state = try MCPOAuthPKCE.makeState()
        XCTAssertGreaterThanOrEqual(state.count, 40)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:53123/callback?state=\(state)&code=auth-code"))
        XCTAssertEqual(try MCPOAuthCallback.parse(url, expectedState: state), "auth-code")
        XCTAssertThrowsError(try MCPOAuthCallback.parse(url, expectedState: "wrong")) { error in
            XCTAssertEqual(error as? MCPError, .oauthStateMismatch)
        }
        let denied = URL(string: "http://127.0.0.1:53123/callback?state=\(state)&error=access_denied")!
        XCTAssertThrowsError(try MCPOAuthCallback.parse(denied, expectedState: state)) { error in
            XCTAssertEqual(error as? MCPError, .oauthAuthorizationDenied)
        }
        let missingCode = URL(string: "http://127.0.0.1:53123/callback?state=\(state)")!
        XCTAssertThrowsError(try MCPOAuthCallback.parse(missingCode, expectedState: state)) { error in
            XCTAssertEqual(error as? MCPError, .oauthCallbackInvalid)
        }
    }

    func testOAuthDiscoveryDynamicRegistrationAndAuthorizationExchange() throws {
        let id = UUID()
        let endpoint = URL(string: "https://mcp.example.com/mcp")!
        var config = MCPServerConfig(id: id, name: "oauth", transport: .streamableHTTP,
                                     url: endpoint.absoluteString)
        config.auth = MCPAuthConfiguration(mode: .oauth)
        let http = FakeMCPOAuthHTTP()
        let keychain = InMemoryMCPSecretStore()
        let auth = MCPAuthenticator(keychain: keychain, http: http)
        let issuer = "https://auth.example.com"
        http.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.absoluteString {
            case "https://mcp.example.com/.well-known/oauth-protected-resource/mcp":
                return try Self.jsonResponse(url: url, [
                    "resource": endpoint.absoluteString,
                    "authorization_servers": [issuer]
                ])
            case "\(issuer)/.well-known/oauth-authorization-server":
                return try Self.jsonResponse(url: url, [
                    "issuer": issuer,
                    "authorization_endpoint": "\(issuer)/authorize",
                    "token_endpoint": "\(issuer)/token",
                    "registration_endpoint": "\(issuer)/register",
                    "revocation_endpoint": "\(issuer)/revoke",
                    "code_challenge_methods_supported": ["S256"],
                    "scopes_supported": ["mcp:read"]
                ])
            case "\(issuer)/register":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try XCTUnwrap(Self.jsonObject(request.httpBody))
                let redirects = try XCTUnwrap(body["redirect_uris"] as? [String])
                XCTAssertEqual(redirects.count, 1)
                XCTAssertTrue(redirects[0].hasPrefix("http://127.0.0.1:"))
                XCTAssertTrue(redirects[0].hasSuffix("/callback"))
                return try Self.jsonResponse(url: url, ["client_id": "dynamic-client"])
            case "\(issuer)/token":
                let fields = Self.formFields(request.httpBody)
                if fields["grant_type"] == "authorization_code" {
                    XCTAssertEqual(fields["code"], "fake-code")
                    XCTAssertEqual(fields["client_id"], "dynamic-client")
                    XCTAssertEqual(fields["code_verifier"]?.count, 43)
                    XCTAssertNotNil(fields["redirect_uri"])
                    return try Self.jsonResponse(url: url, [
                        "access_token": "access-1", "refresh_token": "refresh-1",
                        "token_type": "Bearer", "expires_in": 3600
                    ])
                }
                return try Self.jsonResponse(url: url, [
                    "access_token": "access-2", "refresh_token": "refresh-2", "expires_in": 3600
                ])
            default:
                throw MCPError.http(status: 404)
            }
        }

        // 用真实 loopback socket，但不启动浏览器；openURL 中模拟 ASWebAuthenticationSession 回调。
        var capturedAuthorizationURL: URL?
        let updated = try auth.authorize(config: config) { url in
            capturedAuthorizationURL = url
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let redirect = components.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
                  let state = components.queryItems?.first(where: { $0.name == "state" })?.value,
                  let challenge = components.queryItems?.first(where: { $0.name == "code_challenge" })?.value else {
                return
            }
            Self.lastLoopbackPort = Int(URL(string: redirect)!.port!)
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "code_challenge_method" })?.value, "S256")
            XCTAssertFalse(challenge.isEmpty)
            let callback = URL(string: "\(redirect)?state=\(state)&code=fake-code")!
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                var request = URLRequest(url: callback)
                // 直接请求本机 callback，等价于浏览器重定向；不经过外部网络。
                let task = URLSession.shared.dataTask(with: callback)
                task.resume()
                _ = request
            }
        }
        XCTAssertEqual(updated.clientID, "dynamic-client")
        XCTAssertEqual(updated.tokenEndpoint, "\(issuer)/token")
        XCTAssertNotNil(capturedAuthorizationURL)
        let tokens = try auth.credentials.oauthTokens(for: id)
        XCTAssertEqual(tokens?.accessToken, "access-1")
        XCTAssertEqual(tokens?.refreshToken, "refresh-1")

        var authorizedConfig = config
        authorizedConfig.auth.oauth = updated
        let headers = try auth.headers(for: authorizedConfig)
        XCTAssertEqual(headers["Authorization"], "Bearer access-1")

        // 强制刷新只调用一次 token endpoint，更新并持久化新 token。
        let refreshed = try auth.tokens.accessToken(for: authorizedConfig, forceRefresh: true)
        XCTAssertEqual(refreshed, "access-2")
        XCTAssertEqual(try auth.credentials.oauthTokens(for: id)?.refreshToken, "refresh-2")
        let tokenCalls = http.requests.filter { $0.url?.absoluteString == "\(issuer)/token" }.count
        XCTAssertEqual(tokenCalls, 2) // 第一次授权码 + 一次刷新
    }

    func testOAuthConcurrentRefreshIsDeduplicated() throws {
        let id = UUID()
        var config = MCPServerConfig(id: id, name: "oauth", transport: .streamableHTTP,
                                     url: "https://mcp.example.com/mcp")
        config.auth = MCPAuthConfiguration(mode: .oauth, oauth: MCPOAuthConfiguration(
            clientID: "client", tokenEndpoint: "https://auth.example.com/token"))
        let keychain = InMemoryMCPSecretStore()
        let http = FakeMCPOAuthHTTP()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        http.handler = { request in
            entered.signal()
            release.wait()
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                            httpVersion: nil, headerFields: nil)!
            let body = Data("{\"access_token\":\"shared-new\",\"refresh_token\":\"shared-refresh\",\"expires_in\":3600}".utf8)
            return (body, response)
        }
        let auth = MCPAuthenticator(keychain: keychain, http: http)
        try auth.credentials.saveOAuthTokens(
            MCPOAuthTokenSet(accessToken: "expired", refreshToken: "refresh",
                             expiresAt: Date().addingTimeInterval(-60)), for: id)

        let queue = DispatchQueue(label: "mcp.refresh.test", attributes: .concurrent)
        let group = DispatchGroup()
        let lock = NSLock()
        var tokens: [String] = []
        var errors: [Error] = []
        for _ in 0..<6 {
            group.enter()
            queue.async {
                do {
                    let token = try auth.tokens.accessToken(for: config)
                    lock.lock(); tokens.append(token); lock.unlock()
                } catch {
                    lock.lock(); errors.append(error); lock.unlock()
                }
                group.leave()
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        // 给其他调用进入去重锁的时间，再释放唯一刷新请求。
        Thread.sleep(forTimeInterval: 0.15)
        release.signal()
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(Set(tokens), ["shared-new"])
        XCTAssertEqual(http.requests.count, 1, "并发刷新必须合并为一次 token 请求")
    }

    func testHTTP401RefreshesOAuthAndReplaysRequestOnce() throws {
        let endpoint = URL(string: "https://mcp.example.com/mcp")!
        let tokenEndpoint = URL(string: "https://auth.example.com/token")!
        let id = UUID()
        var config = MCPServerConfig(id: id, name: "oauth", transport: .streamableHTTP,
                                     url: endpoint.absoluteString)
        config.auth = MCPAuthConfiguration(mode: .oauth, oauth: MCPOAuthConfiguration(
            clientID: "client", tokenEndpoint: tokenEndpoint.absoluteString))
        let keychain = InMemoryMCPSecretStore()
        let oauthHTTP = FakeMCPOAuthHTTP()
        oauthHTTP.handler = { request in
            let response = HTTPURLResponse(url: tokenEndpoint, statusCode: 200,
                                            httpVersion: nil, headerFields: nil)!
            return (Data("{\"access_token\":\"new-access\",\"refresh_token\":\"new-refresh\",\"expires_in\":3600}".utf8),
                    response)
        }
        let auth = MCPAuthenticator(keychain: keychain, http: oauthHTTP)
        try auth.credentials.saveOAuthTokens(
            MCPOAuthTokenSet(accessToken: "old-access", refreshToken: "old-refresh",
                             expiresAt: Date().addingTimeInterval(3600)), for: id)

        let counterLock = NSLock()
        var requestCount = 0
        MCPHTTPURLProtocolMock.handler = { request in
            counterLock.lock(); requestCount += 1; let count = requestCount; counterLock.unlock()
            if count == 1 {
                let response = HTTPURLResponse(url: endpoint, statusCode: 401,
                                                httpVersion: nil,
                                                headerFields: ["WWW-Authenticate": "Bearer"])!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: endpoint, statusCode: 202,
                                            httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let transport = MCPStreamableHTTPTransport(endpoint: endpoint,
                                                   session: Self.makeMockSession(),
                                                   config: config,
                                                   authenticator: auth)
        try transport.send(Data("{}".utf8))
        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(header("Authorization", in: MCPHTTPURLProtocolMock.recordedHeaders[0]),
                       "Bearer old-access")
        XCTAssertEqual(header("Authorization", in: MCPHTTPURLProtocolMock.recordedHeaders[1]),
                       "Bearer new-access")
        XCTAssertEqual(oauthHTTP.requests.count, 1)
        transport.close()
    }

    func testOAuthInvalidRefreshRequiresReauthorizationAndClearsTokens() throws {
        let id = UUID()
        var config = MCPServerConfig(id: id, name: "oauth", transport: .streamableHTTP,
                                     url: "https://mcp.example.com/mcp")
        config.auth = MCPAuthConfiguration(mode: .oauth, oauth: MCPOAuthConfiguration(
            clientID: "client", tokenEndpoint: "https://auth.example.com/token"))
        let keychain = InMemoryMCPSecretStore()
        let http = FakeMCPOAuthHTTP()
        http.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400,
                                            httpVersion: nil, headerFields: nil)!
            return (Data("{\"error\":\"invalid_grant\"}".utf8), response)
        }
        let auth = MCPAuthenticator(keychain: keychain, http: http)
        try auth.credentials.saveOAuthTokens(
            MCPOAuthTokenSet(accessToken: "expired", refreshToken: "bad-refresh",
                             expiresAt: Date().addingTimeInterval(-60)), for: id)
        XCTAssertThrowsError(try auth.tokens.accessToken(for: config)) { error in
            XCTAssertEqual(error as? MCPError, .oauthReauthorizationRequired)
        }
        XCTAssertNil(try auth.credentials.oauthTokens(for: id))
    }

    func testOAuthLoopbackRejectsWrongStateWithoutExchangingCode() throws {
        let server = try MCPLoopbackCallbackServer(preferredPort: 0)
        let url = try XCTUnwrap(URL(string: "\(server.redirectURI)?state=wrong&code=must-not-exchange"))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            URLSession.shared.dataTask(with: url).resume()
        }
        let callback = try server.waitForCallback(timeout: 5)
        XCTAssertThrowsError(try MCPOAuthCallback.parse(callback, expectedState: "expected")) { error in
            XCTAssertEqual(error as? MCPError, .oauthStateMismatch)
        }
        server.cancel()
    }

    // MARK: - 测试辅助

    fileprivate static var lastLoopbackPort = 0

    private static func jsonResponse(url: URL, _ object: [String: Any]) throws -> (Data, HTTPURLResponse) {
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200,
                                                       httpVersion: nil,
                                                       headerFields: ["Content-Type": "application/json"]))
        return (data, response)
    }

    fileprivate static func jsonObject(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }

    fileprivate static func formFields(_ data: Data?) -> [String: String] {
        guard let text = data.flatMap({ String(data: $0, encoding: .utf8) }) else { return [:] }
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let value = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            result[key] = value
        }
        return result
    }

    private static let initializeResult: [String: Any] = [
        "protocolVersion": "2025-06-18",
        "serverInfo": ["name": "fake-server", "version": "1.0.0"]
    ]

    private static func envelope(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private static func resultEnvelope(id: Int64?, result: [String: Any]) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "result": result]
        if let id {
            object["id"] = NSNumber(value: id)
        }
        return envelope(object)
    }

    private static func errorEnvelope(id: Int64?, code: Int) -> Data {
        var object: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": "server-side"]
        ]
        if let id {
            object["id"] = NSNumber(value: id)
        }
        return envelope(object)
    }

    private static func makeMockSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MCPHTTPURLProtocolMock.self]
        return URLSession(configuration: configuration)
    }

    private func header(_ name: String, in fields: [String: String]) -> String? {
        for (key, value) in fields where key.lowercased() == name.lowercased() {
            return value
        }
        return nil
    }

    /// 伪 MCP server：initialize / tools/list（两页分页）/ tools/call。
    private static func fakeServerResponse(for envelope: Data) -> Data? {
        guard let object = (try? JSONSerialization.jsonObject(with: envelope)) as? [String: Any],
              let method = object["method"] as? String else { return nil }
        let id = (object["id"] as? NSNumber)?.int64Value

        switch method {
        case "initialize":
            return resultEnvelope(id: id, result: initializeResult)
        case "tools/list":
            let cursor = (object["params"] as? [String: Any])?["cursor"] as? String
            let tools: [[String: Any]] = cursor == nil
                ? [
                    ["name": "alpha",
                     "description": "Alpha",
                     "inputSchema": ["type": "object", "properties": [String: Any]()]],
                    ["name": "beta", "description": "Beta"]
                ]
                : [["name": "gamma", "description": "Gamma"]]
            var result: [String: Any] = ["tools": tools]
            if cursor == nil {
                result["nextCursor"] = "page-2"
            }
            return resultEnvelope(id: id, result: result)
        case "tools/call":
            let params = object["params"] as? [String: Any]
            if params?["name"] as? String == "boom" || params?["name"] as? String == "gamma" {
                return resultEnvelope(id: id, result: [
                    "content": [["type": "text", "text": "boom failure"]],
                    "isError": true
                ])
            }
            if let query = (params?["arguments"] as? [String: Any])?["q"] as? String {
                if query == "multi" {
                    return resultEnvelope(id: id, result: [
                        "content": [["type": "text", "text": "one"], ["type": "text", "text": "two"]]
                    ])
                }
                return resultEnvelope(id: id, result: [
                    "content": [["type": "text", "text": "echo:\(query)"]]
                ])
            }
            return resultEnvelope(id: id, result: ["content": [["type": "text", "text": "pong"]]])
        default:
            return nil
        }
    }
}

/// 伪传输：send 时调用 handler 生成响应帧；receiveMessage 阻塞等待帧或关闭。
final class FakeMCPTransport: MCPTransporting {
    var handler: ((Data) -> Data?)?
    private(set) var sentMessages: [Data] = []

    private let lock = NSLock()
    private var queued: [Data] = []
    private var closed = false
    private let signal = DispatchSemaphore(value: 0)

    func connect() throws {}

    func send(_ message: Data) throws {
        lock.lock()
        if closed {
            lock.unlock()
            throw MCPError.disconnected
        }
        sentMessages.append(message)
        let response = handler?(message)
        lock.unlock()
        if let response {
            enqueue(response)
        }
    }

    func receiveMessage() throws -> Data {
        while true {
            lock.lock()
            if !queued.isEmpty {
                let frame = queued.removeFirst()
                lock.unlock()
                return frame
            }
            let isClosed = closed
            lock.unlock()
            if isClosed {
                throw MCPError.disconnected
            }
            _ = signal.wait(timeout: .now() + 0.05)
        }
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    private func enqueue(_ frame: Data) {
        lock.lock()
        queued.append(frame)
        lock.unlock()
        signal.signal()
    }
}

/// URLProtocol mock：记录请求头与方法，按 handler 返回响应。
final class MCPHTTPURLProtocolMock: URLProtocol {
    static let stateLock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var recordedHeaders: [[String: String]] = []
    static var recordedMethods: [String?] = []

    static func reset() {
        stateLock.lock()
        handler = nil
        recordedHeaders = []
        recordedMethods = []
        stateLock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: MCPError.invalidResponse)
            return
        }
        do {
            let (response, data) = try handler(request)
            Self.stateLock.lock()
            Self.recordedHeaders.append(request.allHTTPHeaderFields ?? [:])
            Self.recordedMethods.append(Self.method(of: request))
            Self.stateLock.unlock()
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func method(of request: URLRequest) -> String? {
        requestBodyObject(of: request)?["method"] as? String
    }

    private static func requestBodyObject(of request: URLRequest) -> [String: Any]? {
        var data = Data()
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
        }
        guard !data.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}


final class InMemoryMCPSecretStore: MCPSecretStoring {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func readData(account: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return values[account]
    }

    func writeData(_ data: Data?, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[account] = data
    }

    func deleteData(account: String) throws {
        lock.lock(); defer { lock.unlock() }
        values.removeValue(forKey: account)
    }
}

final class FakeMCPOAuthHTTP: MCPHTTPRequesting {
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []
    var handler: ((URLRequest) throws -> (Data, HTTPURLResponse))?

    func execute(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let handler = self.handler
        lock.unlock()
        return try XCTUnwrap(handler)(request)
    }
}
