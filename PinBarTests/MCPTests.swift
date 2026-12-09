import XCTest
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

    // MARK: - 测试辅助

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
