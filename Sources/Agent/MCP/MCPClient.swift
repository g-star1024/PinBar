import Foundation

/// 一个 MCP 工具（tools/list 返回的原始形态）。
struct MCPTool: Equatable {
    var name: String
    var description: String?
    /// inputSchema 对象序列化后的 JSON 文本；缺省时由 MCPToolCatalog 补默认 object schema。
    var inputSchemaJSON: String?
}

/// tools/call 的结果。MCP 约定：工具级错误用 isError=true 表达，不映射为 JSON-RPC error。
struct MCPToolCallResult: Equatable {
    var text: String
    var isError: Bool
}

/// resources/list 中的资源元数据。uri/name 必须为非空字符串。
struct MCPResource: Equatable {
    var uri: String
    var name: String
    var description: String?
    var mimeType: String?
}

/// prompts/list 中的参数元数据；required 缺省时保持 nil，不擅自补 false。
struct MCPPromptArgument: Equatable {
    var name: String
    var description: String?
    var required: Bool?
}

struct MCPPrompt: Equatable {
    var name: String
    var description: String?
    var arguments: [MCPPromptArgument]?
}

/// resources/read 的安全文本投影。blob/base64 与其他非文本项只计数，不进入 text。
struct MCPResourceReadResult: Equatable {
    var uri: String
    var mimeType: String?
    var text: String
    var skippedBinaryCount: Int
    var truncated: Bool
}

/// prompts/get 的安全文本投影；不递归展开 embedded resource。
struct MCPPromptGetResult: Equatable {
    var name: String
    var description: String?
    var text: String
    var skippedBinaryCount: Int
    var truncated: Bool
}

enum MCPContentInput {
    /// 只检查是否为空白，不裁剪 URI/name 本身，避免改变服务器标识符。
    @discardableResult
    static func requireNonEmpty(_ value: String) throws -> String {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidArguments
        }
        return value
    }
}

enum MCPArguments {
    /// 空字符串视为空 object；getPrompt 的 arguments_json 同样使用此规则。
    static func object(from json: String) throws -> [String: Any] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw MCPError.invalidArguments
        }
        return dictionary
    }
}

enum MCPTextExtractor {
    /// 同时保证 UTF-8 字节数不超过 48,000；UTF-8 字符数自然也不会超过该值。
    static let maxUTF8Bytes = 48_000

    static func limitedText(from parts: [String]) -> (text: String, truncated: Bool) {
        let joined = parts.joined(separator: "\n\n")
        guard joined.utf8.count > maxUTF8Bytes else { return (joined, false) }
        var result = ""
        result.reserveCapacity(maxUTF8Bytes)
        var usedBytes = 0
        for character in joined {
            let characterBytes = String(character).utf8.count
            if usedBytes + characterBytes > maxUTF8Bytes { break }
            result.append(character)
            usedBytes += characterBytes
        }
        return (result, true)
    }
}

/// 传输层抽象：按帧收发 JSON-RPC 消息。帧格式由实现决定（stdio=换行分帧，HTTP=JSON/SSE）。
protocol MCPTransporting: AnyObject {
    func connect() throws
    func send(_ message: Data) throws
    /// 阻塞读取下一帧；连接关闭/EOF 时抛 MCPError。
    func receiveMessage() throws -> Data
    func close()
    /// initialize 握手完成后的回调（HTTP 传输据此发送 MCP-Protocol-Version 头）。
    func didNegotiateProtocolVersion(_ version: String)
}

extension MCPTransporting {
    func didNegotiateProtocolVersion(_ version: String) {}
}

/// JSON-RPC 2.0 编解码辅助。错误信息故意不包含服务器 message 正文，避免回显敏感内容。
enum MCPJSONRPC {
    static let jsonrpcVersion = "2.0"
    static let fallbackErrorCode = -32603

    static func requestEnvelope(id: Int64, method: String, params: [String: Any]?) throws -> Data {
        var envelope: [String: Any] = [
            "jsonrpc": jsonrpcVersion,
            "id": NSNumber(value: id),
            "method": method
        ]
        if let params {
            envelope["params"] = params
        }
        return try encoded(envelope)
    }

    static func notificationEnvelope(method: String, params: [String: Any]?) throws -> Data {
        var envelope: [String: Any] = [
            "jsonrpc": jsonrpcVersion,
            "method": method
        ]
        if let params {
            envelope["params"] = params
        }
        return try encoded(envelope)
    }

    /// 解析响应帧：返回 result 对象；JSON-RPC error 映射为 MCPError.protocolError（只保留 code）。
    static func resultObject(from frame: Data) throws -> [String: Any] {
        guard let object = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else {
            throw MCPError.invalidResponse
        }
        if let error = object["error"] as? [String: Any] {
            let code = (error["code"] as? NSNumber)?.intValue ?? fallbackErrorCode
            throw MCPError.protocolError(code: code)
        }
        guard let result = object["result"] as? [String: Any] else {
            throw MCPError.invalidResponse
        }
        return result
    }

    static func method(of frame: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else { return nil }
        return object["method"] as? String
    }

    static func requestID(of frame: Data) -> Int64? {
        guard let object = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else { return nil }
        return (object["id"] as? NSNumber)?.int64Value
    }

    private static func encoded(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else { throw MCPError.encoding }
        do {
            return try JSONSerialization.data(withJSONObject: object)
        } catch {
            throw MCPError.encoding
        }
    }
}

/// 换行分帧缓冲：把任意字节流切成以 \n 分隔的 JSON 帧（容忍 CRLF 与 EOF 处无换行）。
/// 单帧超过 maxFrameSize 时清空缓冲并抛 MCPError.framingError。
struct MCPFrameBuffer {
    let maxFrameSize: Int
    private var pending: [UInt8] = []

    init(maxFrameSize: Int) {
        self.maxFrameSize = max(maxFrameSize, 1)
    }

    mutating func append(_ chunk: Data) throws -> [Data] {
        pending.append(contentsOf: [UInt8](chunk))
        var frames: [Data] = []
        while let index = pending.firstIndex(of: 0x0A) {
            var line = Array(pending[..<index])
            pending.removeFirst(index + 1)
            if line.last == 0x0D {
                line.removeLast()
            }
            if line.count > maxFrameSize {
                pending.removeAll(keepingCapacity: false)
                throw MCPError.framingError
            }
            frames.append(Data(line))
        }
        if pending.count > maxFrameSize {
            pending.removeAll(keepingCapacity: false)
            throw MCPError.framingError
        }
        return frames
    }

    /// EOF 时调用：返回残留的未换行帧（可能为 nil）。
    mutating func finish() -> Data? {
        guard !pending.isEmpty else { return nil }
        if pending.last == 0x0D {
            pending.removeLast()
        }
        if pending.count > maxFrameSize {
            pending.removeAll(keepingCapacity: false)
            return nil
        }
        let frame = Data(pending)
        pending.removeAll(keepingCapacity: false)
        return frame
    }
}

/// 等待一次响应的信号量包装；fulfill 幂等，超时/断开/响应三者竞争只会成功一次。
private final class MCPClientPendingReply {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var outcome: Result<Data, MCPError>?
    private var fulfilled = false

    func fulfill(_ result: Result<Data, MCPError>) {
        lock.lock()
        if fulfilled {
            lock.unlock()
            return
        }
        fulfilled = true
        outcome = result
        lock.unlock()
        semaphore.signal()
    }

    func waitResult(timeout: TimeInterval) -> Result<Data, MCPError> {
        guard semaphore.wait(timeout: .now() + timeout) == .success, let outcome else {
            return .failure(.timedOut)
        }
        return outcome
    }
}

/// 单个 MCP server 的 JSON-RPC 客户端：初始化、tools/resources/prompts 的 list/get/call。
///
/// - 线程模型：一条常驻读线程消费传输帧并按请求 id 分发；请求线程用信号量等待。
///   请求可并发，id 单调递增；每个请求独立超时，超时/断开时挂起请求统一失败。
/// - 服务器通知/反向请求（帧含 method）一律忽略，不响应 sampling/createMessage。
/// - 错误一律为 MCPError，不携带服务器响应正文。
final class MCPClient {
    static let clientName = "PinBar"
    static let latestProtocolVersion = "2025-06-18"
    static let supportedProtocolVersions = ["2025-06-18", "2024-11-05"]
    static let maxListPages = 100

    let serverLabel: String
    private let transport: MCPTransporting
    private let requestTimeout: TimeInterval
    private let toolCallTimeout: TimeInterval

    private let lock = NSLock()
    private var pendingReplies: [Int64: MCPClientPendingReply] = [:]
    private var nextRequestID: Int64 = 0
    private var readerStarted = false
    private var closed = false

    private(set) var negotiatedProtocolVersion: String?
    private(set) var remoteServerName: String?
    private(set) var remoteServerVersion: String?

    init(serverLabel: String,
         transport: MCPTransporting,
         requestTimeout: TimeInterval = 30,
         toolCallTimeout: TimeInterval = 120) {
        self.serverLabel = serverLabel
        self.transport = transport
        self.requestTimeout = requestTimeout
        self.toolCallTimeout = toolCallTimeout
    }

    static var clientVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    deinit {
        close()
    }

    /// 建立连接并完成 initialize/initialized 握手。
    func connect() throws {
        try transport.connect()
        startReaderIfNeeded()

        let params: [String: Any] = [
            "protocolVersion": Self.latestProtocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": Self.clientName, "version": Self.clientVersion]
        ]
        let result = try request("initialize", params: params, timeout: requestTimeout)

        guard let version = result["protocolVersion"] as? String,
              Self.supportedProtocolVersions.contains(version) else {
            throw MCPError.unsupportedProtocolVersion
        }
        negotiatedProtocolVersion = version
        transport.didNegotiateProtocolVersion(version)
        if let info = result["serverInfo"] as? [String: Any] {
            remoteServerName = info["name"] as? String
            remoteServerVersion = info["version"] as? String
        }
        try notify("notifications/initialized", params: nil)
    }

    /// 拉取全部工具（处理 nextCursor 分页；重复或超过页数上限的游标视为 paginationLimit）。
    func listTools() throws -> [MCPTool] {
        let items = try listItems(method: "tools/list", collectionKey: "tools")
        return items.compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            var schemaJSON: String?
            if let schema = item["inputSchema"],
               let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]) {
                schemaJSON = String(data: data, encoding: .utf8)
            }
            return MCPTool(name: name,
                           description: item["description"] as? String,
                           inputSchemaJSON: schemaJSON)
        }
    }

    /// 列出全部 resources；不调用 resources/templates/list。
    func listResources() throws -> [MCPResource] {
        try listItems(method: "resources/list", collectionKey: "resources").map { item in
            guard let uri = item["uri"] as? String,
                  let name = item["name"] as? String,
                  !uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidResponse
            }
            return MCPResource(uri: uri,
                               name: name,
                               description: item["description"] as? String,
                               mimeType: item["mimeType"] as? String)
        }
    }

    func listPrompts() throws -> [MCPPrompt] {
        try listItems(method: "prompts/list", collectionKey: "prompts").map { item in
            guard let name = item["name"] as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidResponse
            }
            var arguments: [MCPPromptArgument]?
            if let rawArguments = item["arguments"] as? [[String: Any]] {
                arguments = try rawArguments.map { argument in
                    guard let argumentName = argument["name"] as? String,
                          !argumentName.isEmpty else {
                        throw MCPError.invalidResponse
                    }
                    return MCPPromptArgument(
                        name: argumentName,
                        description: argument["description"] as? String,
                        required: (argument["required"] as? NSNumber)?.boolValue
                    )
                }
            }
            return MCPPrompt(name: name,
                             description: item["description"] as? String,
                             arguments: arguments)
        }
    }

    /// 读取资源文本。资源内容项通常直接包含 text/blob，而不是 type 字段。
    func readResource(uri: String) throws -> MCPResourceReadResult {
        try MCPContentInput.requireNonEmpty(uri)
        let result = try request("resources/read",
                                 params: ["uri": uri],
                                 timeout: requestTimeout)
        guard let contents = result["contents"] as? [[String: Any]] else {
            throw MCPError.invalidResponse
        }
        var texts: [String] = []
        var skippedBinaryCount = 0
        var mimeType: String?
        for item in contents {
            if let text = item["text"] as? String {
                texts.append(text)
                if mimeType == nil { mimeType = item["mimeType"] as? String }
            } else {
                // blob、未知编码及其他非文本内容均不进入模型上下文。
                skippedBinaryCount += 1
            }
        }
        let limited = MCPTextExtractor.limitedText(from: texts)
        return MCPResourceReadResult(uri: uri,
                                     mimeType: mimeType,
                                     text: limited.text,
                                     skippedBinaryCount: skippedBinaryCount,
                                     truncated: limited.truncated)
    }

    /// 获取 prompt，并只提取 prompt messages 中的 text content。
    func getPrompt(name: String, argumentsJSON: String = "") throws -> MCPPromptGetResult {
        try MCPContentInput.requireNonEmpty(name)
        let arguments = try MCPArguments.object(from: argumentsJSON)
        // MCP GetPromptRequest.arguments is map<string,string>; do not silently
        // coerce NSNumber/object values before sending them to the server.
        guard arguments.values.allSatisfy({ $0 is String }) else {
            throw MCPError.invalidArguments
        }
        let params: [String: Any] = ["name": name, "arguments": arguments]
        let result = try request("prompts/get", params: params, timeout: requestTimeout)
        guard let messages = result["messages"] as? [[String: Any]] else {
            throw MCPError.invalidResponse
        }
        var texts: [String] = []
        var skippedBinaryCount = 0
        for message in messages {
            guard let content = message["content"] as? [String: Any] else {
                skippedBinaryCount += 1
                continue
            }
            if (content["type"] as? String) == "text", let text = content["text"] as? String {
                texts.append(text)
            } else {
                skippedBinaryCount += 1
            }
        }
        let limited = MCPTextExtractor.limitedText(from: texts)
        return MCPPromptGetResult(name: name,
                                  description: result["description"] as? String,
                                  text: limited.text,
                                  skippedBinaryCount: skippedBinaryCount,
                                  truncated: limited.truncated)
    }

    /// 调用工具。工具级错误（isError=true）作为结果返回，由上层（MCPManager）决定如何呈现。
    func callTool(_ name: String, argumentsJSON: String) throws -> MCPToolCallResult {
        let arguments = try MCPArguments.object(from: argumentsJSON)

        let result = try request("tools/call",
                                 params: ["name": name, "arguments": arguments],
                                 timeout: toolCallTimeout)
        var texts: [String] = []
        if let content = result["content"] as? [[String: Any]] {
            for item in content where (item["type"] as? String) == "text" {
                if let text = item["text"] as? String {
                    texts.append(text)
                }
            }
        }
        let isError = (result["isError"] as? NSNumber)?.boolValue ?? false
        return MCPToolCallResult(text: texts.joined(separator: "\n\n"), isError: isError)
    }

    /// 所有 list 方法共用游标、重复游标和页数上限保护。
    private func listItems(method: String, collectionKey: String) throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        var cursor: String?
        var seenCursors = Set<String>()

        for _ in 0..<Self.maxListPages {
            var params: [String: Any] = [:]
            if let cursor {
                params["cursor"] = cursor
            }
            let result = try request(method, params: params, timeout: requestTimeout)
            guard let page = result[collectionKey] as? [[String: Any]] else {
                throw MCPError.invalidResponse
            }
            items.append(contentsOf: page)
            guard let nextCursor = result["nextCursor"] as? String,
                  !nextCursor.isEmpty else {
                return items
            }
            guard seenCursors.insert(nextCursor).inserted else {
                throw MCPError.paginationLimit
            }
            cursor = nextCursor
        }
        throw MCPError.paginationLimit
    }

    /// 关闭连接：挂起请求统一以 disconnected 失败，传输层负责进程/会话清理。
    func close() {
        lock.lock()
        let alreadyClosed = closed
        closed = true
        let replies = Array(pendingReplies.values)
        pendingReplies.removeAll()
        lock.unlock()
        for reply in replies {
            reply.fulfill(.failure(.disconnected))
        }
        transport.close()
    }

    // MARK: - 请求

    private func request(_ method: String, params: [String: Any]?, timeout: TimeInterval) throws -> [String: Any] {
        lock.lock()
        if closed {
            lock.unlock()
            throw MCPError.disconnected
        }
        nextRequestID += 1
        let id = nextRequestID
        let reply = MCPClientPendingReply()
        pendingReplies[id] = reply
        lock.unlock()
        defer {
            lock.lock()
            pendingReplies.removeValue(forKey: id)
            lock.unlock()
        }

        let envelope = try MCPJSONRPC.requestEnvelope(id: id, method: method, params: params)
        do {
            try transport.send(envelope)
        } catch {
            throw (error as? MCPError) ?? MCPError.disconnected
        }

        switch reply.waitResult(timeout: timeout) {
        case .success(let frame):
            return try MCPJSONRPC.resultObject(from: frame)
        case .failure(let error):
            throw error
        }
    }

    private func notify(_ method: String, params: [String: Any]?) throws {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        if isClosed {
            throw MCPError.disconnected
        }
        let envelope = try MCPJSONRPC.notificationEnvelope(method: method, params: params)
        do {
            try transport.send(envelope)
        } catch {
            throw (error as? MCPError) ?? MCPError.disconnected
        }
    }

    // MARK: - 读线程

    private func startReaderIfNeeded() {
        lock.lock()
        if readerStarted || closed {
            lock.unlock()
            return
        }
        readerStarted = true
        lock.unlock()
        let thread = Thread { [weak self] in
            self?.runReaderLoop()
        }
        thread.name = "com.pinbar.mcp.reader"
        thread.start()
    }

    private func runReaderLoop() {
        while true {
            lock.lock()
            let isClosed = closed
            lock.unlock()
            if isClosed {
                return
            }
            do {
                let frame = try transport.receiveMessage()
                handleFrame(frame)
            } catch {
                failAllPending(with: (error as? MCPError) ?? .disconnected)
                return
            }
        }
    }

    private func handleFrame(_ frame: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else { return }
        // 含 method 的是服务器通知/请求，首期不支持，直接丢弃。
        guard object["method"] == nil else { return }
        guard let id = (object["id"] as? NSNumber)?.int64Value else { return }
        lock.lock()
        let reply = pendingReplies[id]
        lock.unlock()
        reply?.fulfill(.success(frame))
    }

    private func failAllPending(with error: MCPError) {
        lock.lock()
        let replies = Array(pendingReplies.values)
        pendingReplies.removeAll()
        lock.unlock()
        for reply in replies {
            reply.fulfill(.failure(error))
        }
    }
}
