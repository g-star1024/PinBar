import Foundation
import Darwin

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
    private let authenticator: MCPAuthenticator?
    private let ioLock = NSLock()
    private var process: MCPChildProcess?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var frameBuffer = MCPFrameBuffer(maxFrameSize: MCPStdioTransport.maxFrameSize)
    private var bufferedFrames: [Data] = []
    private var stderrBuffer = Data()
    private var closed = false

    init(config: MCPServerConfig, authenticator: MCPAuthenticator? = nil) {
        self.config = config
        self.authenticator = authenticator
    }

    func connect() throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard !closed else { throw MCPError.disconnected }

        var environment = ProcessInfo.processInfo.environment
            .merging(config.environment) { _, overrideValue in overrideValue }
        if !config.secretEnvironmentKeys.isEmpty {
            guard let authenticator else {
                throw MCPError.missingCredential
            }
            for key in config.secretEnvironmentKeys {
                guard let value = try authenticator.credentials.environmentValue(
                    key: key, serverID: config.id), !value.isEmpty else {
                    throw MCPError.missingCredential
                }
                environment[key] = value
            }
        }
        guard let executablePath = Self.resolveExecutable(command: config.command,
                                                          environment: environment) else {
            throw MCPError.processLaunchFailed
        }

        var inputPipe = [Int32](repeating: 0, count: 2)
        var outputPipe = [Int32](repeating: 0, count: 2)
        var errorPipe = [Int32](repeating: 0, count: 2)
        guard pipe(&inputPipe) == 0, pipe(&outputPipe) == 0, pipe(&errorPipe) == 0 else {
            Darwin.close(inputPipe[0]); Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0]); Darwin.close(outputPipe[1])
            Darwin.close(errorPipe[0]); Darwin.close(errorPipe[1])
            throw MCPError.processLaunchFailed
        }

        let pid: pid_t
        do {
            pid = try MCPChildProcess.spawn(
                executablePath: executablePath,
                arguments: [config.command] + config.arguments,
                environment: environment.map { "\($0.key)=\($0.value)" },
                stdinReadFD: inputPipe[0],
                stdoutWriteFD: outputPipe[1],
                stderrWriteFD: errorPipe[1]
            )
        } catch {
            Darwin.close(inputPipe[0]); Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0]); Darwin.close(outputPipe[1])
            Darwin.close(errorPipe[0]); Darwin.close(errorPipe[1])
            throw MCPError.processLaunchFailed
        }

        // 子进程端描述符由父进程关闭；父进程端转交 FileHandle 管理。
        Darwin.close(inputPipe[0])
        Darwin.close(outputPipe[1])
        Darwin.close(errorPipe[1])
        let stdinWrite = FileHandle(fileDescriptor: inputPipe[1], closeOnDealloc: true)
        let stdoutRead = FileHandle(fileDescriptor: outputPipe[0], closeOnDealloc: true)
        let stderrRead = FileHandle(fileDescriptor: errorPipe[0], closeOnDealloc: true)
        let stderrHandle = stderrRead
        stderrHandle.readabilityHandler = { [weak self] handle in
            self?.consumeStderr(from: handle)
        }

        self.process = MCPChildProcess(pid: pid)
        stdinHandle = stdinWrite
        stdoutHandle = stdoutRead
        self.stderrHandle = stderrHandle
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
        let stderrHandle = self.stderrHandle
        self.process = nil
        self.stdinHandle = nil
        self.stdoutHandle = nil
        self.stderrHandle = nil
        self.bufferedFrames = []
        ioLock.unlock()

        stderrHandle?.readabilityHandler = nil
        guard let process else { return }
        let pid = process.pid
        kill(-pid, SIGTERM)

        // 轮询而不是 waitUntilExit 无限等待：忽略 SIGTERM 的 helper 必须被
        // SIGKILL 升级；关闭上限约 1.5s，调用方仍应在后台线程执行。
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            // 父进程可能先退出，但其子进程仍留在独立进程组。不能只因
            // waitpid 回收了父进程就跳过整组清理。
            let parentRunning = process.isRunning
            if !parentRunning && !Self.processGroupExists(pid) { break }
            if !parentRunning {
                // 给已经收到 SIGTERM 的组内子进程同样的退出宽限期。
                Thread.sleep(forTimeInterval: 0.02)
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        // 无论父进程是否已退出，都对负 pid 升级，清理残留子进程。
        kill(-pid, SIGKILL)
        if process.isRunning { kill(pid, SIGKILL) }
        let reapDeadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < reapDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if !process.isRunning {
            process.reap()
        } else {
            NSLog("PinBar MCP helper pid \(pid) did not exit after SIGKILL")
        }
    }

    // MARK: - 私有

    private static func processGroupExists(_ pid: pid_t) -> Bool {
        // kill(pgid, 0) 不发送信号；EPERM 表示组内仍有其他用户的进程，
        // 对当前 helper 场景也按“仍存在”处理，继续执行清理与日志。
        if kill(-pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private func consumeStderr(from handle: FileHandle) {
        let chunk: Data
        if #available(macOS 10.15.4, *) {
            do { chunk = try handle.read(upToCount: 64 * 1024) ?? Data() }
            catch { handle.readabilityHandler = nil; return }
        } else {
            chunk = handle.availableData
        }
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

/// posix_spawn 在 exec 前设置 POSIX_SPAWN_SETPGROUP，消除启动后再 setpgid 的竞态。
private final class MCPChildProcess {
    let pid: pid_t
    private var status: Int32 = 0
    private var reaped = false

    init(pid: pid_t) { self.pid = pid }

    var isRunning: Bool {
        guard !reaped else { return false }
        var result: Int32 = 0
        while true {
            let waited = waitpid(pid, &result, WNOHANG)
            if waited == pid {
                status = result
                reaped = true
                return false
            }
            if waited == 0 { return true }
            if errno == EINTR { continue }
            // ECHILD 表示已由其他路径回收；不应因此继续 kill。
            if errno == ECHILD { reaped = true }
            return false
        }
    }

    func reap() {
        guard !reaped else { return }
        var result: Int32 = 0
        while waitpid(pid, &result, 0) < 0 && errno == EINTR {}
        status = result
        reaped = true
    }

    static func spawn(executablePath: String,
                      arguments: [String],
                      environment: [String],
                      stdinReadFD: Int32,
                      stdoutWriteFD: Int32,
                      stderrWriteFD: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0,
              posix_spawnattr_init(&attributes) == 0 else {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
            throw MCPError.processLaunchFailed
        }
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }

        posix_spawn_file_actions_adddup2(&actions, stdinReadFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdoutWriteFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stderrWriteFD, STDERR_FILENO)
        // 关闭仅属于父进程的原始描述符；dup2 后的标准描述符由 spawn 自动继承。
        if stdinReadFD > STDERR_FILENO {
            posix_spawn_file_actions_addclose(&actions, stdinReadFD)
        }
        if stdoutWriteFD > STDERR_FILENO {
            posix_spawn_file_actions_addclose(&actions, stdoutWriteFD)
        }
        if stderrWriteFD > STDERR_FILENO {
            posix_spawn_file_actions_addclose(&actions, stderrWriteFD)
        }
        let flags = Int16(POSIX_SPAWN_SETPGROUP)
        _ = posix_spawnattr_setflags(&attributes, flags)
        _ = posix_spawnattr_setpgroup(&attributes, 0)

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer {
            for pointer in argv where pointer != nil { free(pointer) }
            for pointer in envp where pointer != nil { free(pointer) }
        }
        var pid: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { envpBuffer in
                posix_spawn(&pid, executablePath, &actions, &attributes,
                            argvBuffer.baseAddress, envpBuffer.baseAddress)
            }
        }
        guard result == 0 else { throw MCPError.processLaunchFailed }
        return pid
    }
}

/// Streamable HTTP 传输（MCP 2025-06-18 规范子集）：
/// - 每条消息 POST JSON，`Accept: application/json, text/event-stream`。
/// - 响应可为 application/json（单帧）或 text/event-stream（请求作用域 SSE，逐事件提取 JSON-RPC 消息）。
/// - 通知（无 id）返回 202 Accepted，不产生帧。
/// - 响应中的 `Mcp-Session-Id` 被记住并附在后续请求上；404 视为会话失效（disconnected）。
/// - 握手后随请求发送 `MCP-Protocol-Version`。
/// - 支持 Bearer、自定义 Header 与 OAuth access token；401 时 OAuth 可刷新后重放一次。
final class MCPStreamableHTTPTransport: MCPTransporting {
    static let sessionHeaderName = "Mcp-Session-Id"
    static let protocolVersionHeaderName = "MCP-Protocol-Version"
    static let acceptHeaderValue = "application/json, text/event-stream"

    private let endpoint: URL
    private let session: URLSession
    private let config: MCPServerConfig?
    private let authenticator: MCPAuthenticator?
    private let queueLock = NSLock()
    private var queuedFrames: [Result<Data, MCPError>] = []
    private let frameSignal = DispatchSemaphore(value: 0)
    private var closed = false
    private var sessionID: String?
    private var protocolVersion: String?

    init(endpoint: URL,
         session: URLSession = MCPStreamableHTTPTransport.defaultSession(),
         config: MCPServerConfig? = nil,
         authenticator: MCPAuthenticator? = nil) {
        self.endpoint = endpoint
        self.session = session
        self.config = config
        self.authenticator = authenticator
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
        try performSend(message, allowUnauthorizedRetry: true)
    }

    private func performSend(_ message: Data, allowUnauthorizedRetry: Bool) throws {
        let request = try makeRequest(body: message)
        let signal = DispatchSemaphore(value: 0)
        let statusLock = NSLock()
        var httpStatus: Int?
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode
            if let http = response as? HTTPURLResponse, status == 401, let config = self?.config {
                let challenge = Self.resourceMetadataChallenge(from: http)
                self?.authenticator?.recordResourceMetadataChallenge(challenge, for: config.id)
            }
            if status == 401, allowUnauthorizedRetry,
               let config = self?.config, config.auth.mode == .oauth {
                // 第一次 401 不入队错误；刷新后仅重放这一次请求。
                statusLock.lock()
                httpStatus = status
                statusLock.unlock()
                signal.signal()
                return
            }
            self?.handleResponse(data: data, response: response, error: error)
            statusLock.lock()
            httpStatus = status
            statusLock.unlock()
            signal.signal()
        }
        task.resume()
        // 不能持锁等待：完成回调需要 queueLock 入队帧，会造成死锁。
        if signal.wait(timeout: .now() + 60) == .timedOut {
            task.cancel()
            throw MCPError.timedOut
        }
        statusLock.lock()
        let status = httpStatus
        statusLock.unlock()
        if status == 401, allowUnauthorizedRetry,
           let config, let authenticator, config.auth.mode == .oauth {
            let refreshed = try authenticator.refreshAfterUnauthorized(config: config)
            if refreshed {
                try performSend(message, allowUnauthorizedRetry: false)
            }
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

    private func makeRequest(body: Data) throws -> URLRequest {
        queueLock.lock()
        let currentSessionID = sessionID
        let currentProtocolVersion = protocolVersion
        queueLock.unlock()

        var request = URLRequest(url: endpoint)
        if let config, let authenticator {
            let authHeaders = try authenticator.headers(for: config)
            for (name, value) in authHeaders {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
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
        case 401:
            let error: MCPError = config?.auth.mode == .oauth
                ? .oauthReauthorizationRequired : .authenticationFailed
            enqueue(.failure(error))
        case 403:
            enqueue(.failure(.http(status: http.statusCode)))
        case 404:
            enqueue(.failure(.disconnected)) // 会话过期或未知
        default:
            enqueue(.failure(.http(status: http.statusCode)))
        }
    }

    private static func resourceMetadataChallenge(from response: HTTPURLResponse) -> String? {
        guard let header = response.value(forHTTPHeaderField: "WWW-Authenticate") else { return nil }
        // 只提取 resource_metadata 参数，不记录完整 WWW-Authenticate（可能含其他敏感参数）。
        let pattern = #"(?i)resource_metadata\s*=\s*"?([^",\s]+)"?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: header,
                                           range: NSRange(header.startIndex..<header.endIndex, in: header)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: header) else { return nil }
        return String(header[range])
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
