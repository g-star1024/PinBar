import Foundation

/// stdio 传输：以子进程运行 MCP server，用换行分帧的 JSON-RPC 通信。
///
/// - stderr 持续读取进有限缓冲（防止 server 因 stderr 管道写满而阻塞），内容不进错误信息。
/// - close() 终止子进程（SIGTERM → 1.5s 后升级 SIGKILL）并 waitUntilExit 回收，避免僵尸进程。
/// - 单帧超过 maxFrameSize 抛 MCPError.framingError。
/// - close() 最长阻塞约 1.5s，调用方应避免在主线程执行。
final class MCPStdioTransport: MCPTransporting {
    static let maxFrameSize = 4 * 1024 * 1024
    static let maxStderrBytes = 8 * 1024

    private let config: MCPServerConfig
    private let ioLock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrPipe: Pipe?
    private var frameBuffer = MCPFrameBuffer(maxFrameSize: MCPStdioTransport.maxFrameSize)
    private var bufferedFrames: [Data] = []
    private var stderrBuffer = Data()
    private var closed = false

    init(config: MCPServerConfig) {
        self.config = config
    }

    func connect() throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard !closed else { throw MCPError.disconnected }

        let environment = ProcessInfo.processInfo.environment
            .merging(config.environment) { _, overrideValue in overrideValue }
        guard let executablePath = Self.resolveExecutable(command: config.command,
                                                          environment: environment) else {
            throw MCPError.processLaunchFailed
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = config.arguments
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consumeStderr(from: handle)
        }

        do {
            try process.run()
        } catch {
            throw MCPError.processLaunchFailed
        }

        self.process = process
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        self.stderrPipe = stderrPipe
        frameBuffer = MCPFrameBuffer(maxFrameSize: Self.maxFrameSize)
        bufferedFrames = []
    }

    func send(_ message: Data) throws {
        var frame = message
        frame.append(0x0A)
        ioLock.lock()
        defer { ioLock.unlock() }
        guard !closed, let process, process.isRunning, let stdinHandle else {
            throw MCPError.disconnected
        }
        if #available(macOS 13.0, *) {
            try stdinHandle.write(contentsOf: frame)
        } else {
            stdinHandle.write(frame)
        }
    }

    func receiveMessage() throws -> Data {
        while true {
            ioLock.lock()
            if let frame = bufferedFrames.first {
                bufferedFrames.removeFirst()
                ioLock.unlock()
                return frame
            }
            let handle = stdoutHandle
            ioLock.unlock()
            guard let handle else { throw MCPError.disconnected }

            let chunk = handle.availableData // 阻塞直到有数据或 EOF
            ioLock.lock()
            defer { ioLock.unlock() }
            do {
                bufferedFrames.append(contentsOf: try frameBuffer.append(chunk))
            } catch {
                bufferedFrames = []
                frameBuffer = MCPFrameBuffer(maxFrameSize: Self.maxFrameSize)
                throw error
            }
            if chunk.isEmpty, let trailing = frameBuffer.finish() {
                bufferedFrames.append(trailing)
            }
            if chunk.isEmpty, bufferedFrames.isEmpty {
                throw MCPError.disconnected
            }
        }
    }

    func close() {
        ioLock.lock()
        if closed {
            ioLock.unlock()
            return
        }
        closed = true
        let process = self.process
        let stderrPipe = self.stderrPipe
        self.process = nil
        self.stdinHandle = nil
        self.stdoutHandle = nil
        self.stderrPipe = nil
        self.bufferedFrames = []
        ioLock.unlock()

        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        if let process {
            if process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                    if process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
            }
            process.waitUntilExit()
        }
    }

    // MARK: - 私有

    private func consumeStderr(from handle: FileHandle) {
        let chunk = handle.availableData
        guard !chunk.isEmpty else {
            handle.readabilityHandler = nil
            return
        }
        ioLock.lock()
        stderrBuffer.append(chunk)
        let overflow = stderrBuffer.count - Self.maxStderrBytes
        if overflow > 0 {
            stderrBuffer.removeFirst(min(overflow, stderrBuffer.count))
        }
        ioLock.unlock()
        // 缓冲内容只用于防止管道背压，不进日志、不进错误信息。
    }

    /// 解析可执行文件路径：含路径分隔符时直接校验，否则在 PATH 下查找；找不到抛 processLaunchFailed。
    static func resolveExecutable(command: String, environment: [String: String]) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fileManager = FileManager.default
        if trimmed.contains("/") {
            return fileManager.isExecutableFile(atPath: trimmed) ? trimmed : nil
        }
        let searchPaths = environment["PATH"]
            ?? ProcessInfo.processInfo.environment["PATH"]
            ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for folder in searchPaths.split(separator: ":") {
            let candidate = "\(folder)/\(trimmed)"
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}

/// Streamable HTTP 传输（MCP 2025-06-18 规范子集）：
/// - 每条消息 POST JSON，`Accept: application/json, text/event-stream`。
/// - 响应可为 application/json（单帧）或 text/event-stream（请求作用域 SSE，逐事件提取 JSON-RPC 消息）。
/// - 通知（无 id）返回 202 Accepted，不产生帧。
/// - 响应中的 `Mcp-Session-Id` 被记住并附在后续请求上；404 视为会话失效（disconnected）。
/// - 握手后随请求发送 `MCP-Protocol-Version`。
/// - 首期不做鉴权/OAuth；endpoint 需匿名可访问。
final class MCPStreamableHTTPTransport: MCPTransporting {
    static let sessionHeaderName = "Mcp-Session-Id"
    static let protocolVersionHeaderName = "MCP-Protocol-Version"
    static let acceptHeaderValue = "application/json, text/event-stream"

    private let endpoint: URL
    private let session: URLSession
    private let queueLock = NSLock()
    private var queuedFrames: [Result<Data, MCPError>] = []
    private let frameSignal = DispatchSemaphore(value: 0)
    private var closed = false
    private var sessionID: String?
    private var protocolVersion: String?

    init(endpoint: URL, session: URLSession = MCPStreamableHTTPTransport.defaultSession()) {
        self.endpoint = endpoint
        self.session = session
    }

    static func defaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }

    /// 仅供测试/诊断读取当前会话 id。
    var currentSessionID: String? {
        queueLock.lock()
        defer { queueLock.unlock() }
        return sessionID
    }

    func connect() throws {}

    func didNegotiateProtocolVersion(_ version: String) {
        queueLock.lock()
        protocolVersion = version
        queueLock.unlock()
    }

    /// 同步发送：阻塞直到 POST 完成（202 / JSON / SSE 帧已入队）。受 URLSession 超时约束。
    func send(_ message: Data) throws {
        queueLock.lock()
        guard !closed else {
            queueLock.unlock()
            throw MCPError.disconnected
        }
        queueLock.unlock()
        let request = makeRequest(body: message)
        let signal = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            self?.handleResponse(data: data, response: response, error: error)
            signal.signal()
        }
        task.resume()
        // 不能持锁等待：完成回调需要 queueLock 入队帧，会造成死锁。
        if signal.wait(timeout: .now() + 60) == .timedOut {
            task.cancel()
            throw MCPError.timedOut
        }
    }

    func receiveMessage() throws -> Data {
        while true {
            queueLock.lock()
            if !queuedFrames.isEmpty {
                let item = queuedFrames.removeFirst()
                queueLock.unlock()
                return try item.get()
            }
            let isClosed = closed
            queueLock.unlock()
            if isClosed {
                throw MCPError.disconnected
            }
            _ = frameSignal.wait(timeout: .now() + 0.25)
        }
    }

    func close() {
        queueLock.lock()
        if closed {
            queueLock.unlock()
            return
        }
        closed = true
        queueLock.unlock()
        session.invalidateAndCancel()
    }

    // MARK: - 私有

    private func makeRequest(body: Data) -> URLRequest {
        queueLock.lock()
        let currentSessionID = sessionID
        let currentProtocolVersion = protocolVersion
        queueLock.unlock()

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.acceptHeaderValue, forHTTPHeaderField: "Accept")
        if let currentSessionID {
            request.setValue(currentSessionID, forHTTPHeaderField: Self.sessionHeaderName)
        }
        if let currentProtocolVersion {
            request.setValue(currentProtocolVersion, forHTTPHeaderField: Self.protocolVersionHeaderName)
        }
        return request
    }

    private func handleResponse(data: Data?, response: URLResponse?, error: Error?) {
        if let error {
            let code = (error as NSError).code
            enqueue(code == NSURLErrorCancelled ? .failure(.cancelled) : .failure(.network(code: code)))
            return
        }
        guard let http = response as? HTTPURLResponse else {
            enqueue(.failure(.invalidResponse))
            return
        }
        if let headerSessionID = http.value(forHTTPHeaderField: Self.sessionHeaderName),
           !headerSessionID.isEmpty {
            queueLock.lock()
            sessionID = headerSessionID
            queueLock.unlock()
        }
        switch http.statusCode {
        case 202:
            return // 通知已接收，无响应帧
        case 200...299:
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if contentType.contains("text/event-stream") {
                enqueueSSE(data ?? Data())
            } else if let data, !data.isEmpty {
                enqueue(.success(data))
            } else {
                enqueue(.failure(.emptyResponse))
            }
        case 404:
            enqueue(.failure(.disconnected)) // 会话过期或未知
        default:
            enqueue(.failure(.http(status: http.statusCode)))
        }
    }

    private func enqueueSSE(_ payload: Data) {
        var parser = SSEParser()
        var events = parser.append(payload)
        events.append(contentsOf: parser.finish())

        var enqueued = 0
        for event in events {
            let trimmed = event.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "[DONE]",
                  let frame = trimmed.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: frame)) != nil else {
                continue
            }
            enqueue(.success(frame))
            enqueued += 1
        }
        if enqueued == 0 {
            enqueue(.failure(.emptyResponse))
        }
    }

    private func enqueue(_ item: Result<Data, MCPError>) {
        queueLock.lock()
        queuedFrames.append(item)
        queueLock.unlock()
        frameSignal.signal()
    }
}
