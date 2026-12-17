import Foundation
import CryptoKit

// MARK: - 错误

enum AgentToolError: Error, Equatable {
    case invalidPath(String)
    case pathOutsideRoot(String)
    case symlinkEscape(String)
    case notAFile(String)
    case notADirectory(String)
    case parentDirectoryMissing(String)
    case fileNotFound(String)
    case readFailed(String)
    case writeFailed(String)
    case invalidArguments(String)
    case missingParameter(String)
    case invalidParameter(String)
    case hashConflict(provided: String, actual: String)
    case expectedNewFileButExists(String)
    case changedDuringApproval
    case commandLaunchFailed(String)
    case commandTimedOut
    case commandCancelled
    case rejectedByUser
    case duplicateToolName(String)
    case unknownTool(String)
    case approvalUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return LT("Agent", "error.invalid_path", path)
        case .pathOutsideRoot(let path):
            return LT("Agent", "error.path_outside_root", path)
        case .symlinkEscape(let path):
            return LT("Agent", "error.symlink_escape", path)
        case .notAFile(let path):
            return LT("Agent", "error.not_a_file", path)
        case .notADirectory(let path):
            return LT("Agent", "error.not_a_directory", path)
        case .parentDirectoryMissing(let path):
            return LT("Agent", "error.parent_missing", path)
        case .fileNotFound(let path):
            return LT("Agent", "error.file_not_found", path)
        case .readFailed(let path):
            return LT("Agent", "error.read_failed", path)
        case .writeFailed(let path):
            return LT("Agent", "error.write_failed", path)
        case .invalidArguments(let snippet):
            return LT("Agent", "error.invalid_arguments", snippet)
        case .missingParameter(let key):
            return LT("Agent", "error.missing_parameter", key)
        case .invalidParameter(let key):
            return LT("Agent", "error.invalid_parameter", key)
        case .hashConflict(let provided, let actual):
            return LT("Agent", "error.hash_conflict", provided, actual)
        case .expectedNewFileButExists(let path):
            return LT("Agent", "error.expected_new_file", path)
        case .changedDuringApproval:
            return LT("Agent", "error.changed_during_approval")
        case .commandLaunchFailed(let message):
            return LT("Agent", "error.command_launch_failed", message)
        case .commandTimedOut:
            return LT("Agent", "error.command_timed_out")
        case .commandCancelled:
            return LT("Agent", "error.command_cancelled")
        case .rejectedByUser:
            return LT("Agent", "error.rejected_by_user")
        case .duplicateToolName(let name):
            return LT("Agent", "error.duplicate_tool_name", name)
        case .unknownTool(let name):
            return LT("Agent", "error.unknown_tool", name)
        case .approvalUnavailable:
            return LT("Agent", "error.approval_unavailable")
        }
    }
}

// MARK: - 工具契约

/// 可中断执行的句柄（run_command 用它实现取消即终止进程）。
protocol AgentToolCancellable: AnyObject {
    func cancel()
}

/// 单个工具的执行契约。
protocol AgentToolExecuting: AnyObject {
    var definition: AIToolDefinition { get }
    /// true 时由 Orchestrator 通过审批入口逐次请求用户批准；
    /// 审批永远一次性有效，不允许"永久允许"。
    var requiresApproval: Bool { get }
    /// 执行结果通过 completion 回传（可能在任意线程）。
    /// 可中断的工具返回 cancellable，否则返回 nil。
    @discardableResult
    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable?
}

/// 工具执行上下文：路径策略 + 审批入口 + 审批事件通知。
final class AgentToolContext {
    let policy: AgentPathPolicy
    /// 审批入口由 Orchestrator 注入；测试可注入自动批准/拒绝实现。
    let approval: AgentApprovalHandling
    /// 审批请求产生时的通知回调（时间线用），可为 nil。
    let onApprovalRequested: ((AgentApprovalRequest) -> Void)?

    private let stateLock = NSLock()
    /// 审批通过后异步启动的可中断句柄（如运行中的命令进程）。
    private var activeCancellable: AgentToolCancellable?

    init(policy: AgentPathPolicy,
         approval: AgentApprovalHandling,
         onApprovalRequested: ((AgentApprovalRequest) -> Void)? = nil) {
        self.policy = policy
        self.approval = approval
        self.onApprovalRequested = onApprovalRequested
    }

    /// 逐次审批：每次调用都必须等待用户现场决定，无任何持久化允许。
    func requestApproval(_ request: AgentApprovalRequest,
                         completion: @escaping (AgentApprovalDecision) -> Void) {
        DispatchQueue.main.async { [onApprovalRequested] in
            onApprovalRequested?(request)
        }
        approval.requestApproval(request, completion: completion)
    }

    /// run_command 等工具在审批通过后启动的可中断句柄；工具结束或被取消时清除。
    func registerActiveCancellable(_ handle: AgentToolCancellable?) {
        stateLock.lock()
        activeCancellable = handle
        stateLock.unlock()
    }

    /// 供外部（Orchestrator.cancel）终止异步启动的进程；句柄为 nil 时无操作。
    func cancelActiveCancellable() {
        stateLock.lock()
        let handle = activeCancellable
        activeCancellable = nil
        stateLock.unlock()
        handle?.cancel()
    }
}

// MARK: - 内置工具

enum AgentBuiltinToolName: String, CaseIterable {
    case listDirectory = "list_directory"
    case readFile = "read_file"
    case writeFile = "write_file"
    case runCommand = "run_command"
}

class AgentBuiltinTool {
    let definition: AIToolDefinition
    let policy: AgentPathPolicy

    init(name: String, description: String, parameters: [String: Any], policy: AgentPathPolicy) {
        let parametersJSON = (try? String(
            data: JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys]),
            encoding: .utf8
        )) ?? "{}"
        self.definition = AIToolDefinition(name: name,
                                           description: description,
                                           parametersJSON: parametersJSON)
        self.policy = policy
    }

    func parseArguments(_ json: String) throws -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            let snippet = json.isEmpty ? "(empty)" : String(json.prefix(200))
            throw AgentToolError.invalidArguments(snippet)
        }
        return dictionary
    }

    func stringArgument(_ key: String, in arguments: [String: Any]) throws -> String {
        guard let value = arguments[key] else {
            throw AgentToolError.missingParameter(key)
        }
        guard let string = value as? String else {
            throw AgentToolError.invalidParameter(key)
        }
        return string
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: list_directory

final class AgentListDirectoryTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = false

    private static let maxEntries = 2000

    init(policy: AgentPathPolicy) {
        super.init(name: AgentBuiltinToolName.listDirectory.rawValue,
                   description: LT("Agent", "tool.list_directory.desc"),
                   parameters: [
                       "type": "object",
                       "properties": [
                           "path": ["type": "string",
                                    "description": "Relative path inside the working directory; \".\" lists the root."]
                       ],
                       "required": ["path"]
                   ],
                   policy: policy)
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        do {
            let arguments = try parseArguments(argumentsJSON)
            let rawPath = try stringArgument("path", in: arguments)
            let url = try policy.resolve(rawPath)

            let items: [URL]
            do {
                items = try FileManager.default.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
                )
            } catch {
                throw AgentToolError.notADirectory(url.path)
            }

            var lines: [String] = []
            let sorted = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for item in sorted.prefix(Self.maxEntries) {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let suffix = (values?.isDirectory ?? false) ? "/" : ""
                let size = values?.fileSize.map { " (\($0)B)" } ?? ""
                lines.append(item.lastPathComponent + suffix + size)
            }
            if sorted.count > Self.maxEntries {
                lines.append(LT("Agent", "tool.list_directory.entries_omitted",
                                sorted.count - Self.maxEntries))
            }

            let header = LT("Agent", "tool.list_directory.result", sorted.count, url.path)
            let (text, _) = AgentPathPolicy.truncatedText(from: (header + "\n" + lines.joined(separator: "\n")))
            completion(.success(text))
        } catch let toolError as AgentToolError {
            completion(.failure(toolError))
        } catch {
            completion(.failure(.readFailed(String(describing: error))))
        }
        return nil
    }
}

// MARK: read_file

final class AgentReadFileTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = false

    init(policy: AgentPathPolicy) {
        super.init(name: AgentBuiltinToolName.readFile.rawValue,
                   description: LT("Agent", "tool.read_file.desc"),
                   parameters: [
                       "type": "object",
                       "properties": [
                           "path": ["type": "string",
                                    "description": "Relative path inside the working directory."]
                       ],
                       "required": ["path"]
                   ],
                   policy: policy)
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        do {
            let arguments = try parseArguments(argumentsJSON)
            let rawPath = try stringArgument("path", in: arguments)
            let url = try policy.resolve(rawPath)
            let (data, truncated) = try policy.readData(at: url)

            var output = String(decoding: data, as: UTF8.self)
            if truncated {
                output += "\n" + LT("Agent", "tool.read_file.truncated", AgentPathPolicy.maxReadBytes)
            }
            let (capped, _) = AgentPathPolicy.truncatedText(from: output)
            completion(.success(capped))
        } catch let toolError as AgentToolError {
            completion(.failure(toolError))
        } catch {
            completion(.failure(.readFailed(String(describing: error))))
        }
        return nil
    }
}

// MARK: write_file

final class AgentWriteFileTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = true

    init(policy: AgentPathPolicy) {
        super.init(name: AgentBuiltinToolName.writeFile.rawValue,
                   description: LT("Agent", "tool.write_file.desc"),
                   parameters: [
                       "type": "object",
                       "properties": [
                           "path": ["type": "string",
                                    "description": "Relative path inside the working directory."],
                           "content": ["type": "string",
                                       "description": "Full new content of the file."],
                           "base_sha256": ["type": "string",
                                           "description": "SHA-256 of the file being replaced; empty string when creating a new file."]
                       ],
                       "required": ["path", "content"]
                   ],
                   policy: policy)
    }

    /// base_sha256 中的"新建文件"标记。
    static func isNewFileMarker(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty || trimmed == "new" || trimmed == "create"
    }

    static func normalizedHash(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        do {
            let arguments = try parseArguments(argumentsJSON)
            let rawPath = try stringArgument("path", in: arguments)
            let content = try stringArgument("content", in: arguments)
            let baseHash = ((arguments["base_sha256"] as? String) ?? "")

            let url = try policy.resolve(rawPath)
            let fileManager = FileManager.default
            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if exists && isDirectory.boolValue {
                throw AgentToolError.notAFile(url.path)
            }

            let newData = Data(content.utf8)
            var currentData = Data()
            let isNewFile: Bool
            if exists {
                do {
                    currentData = try Data(contentsOf: url)
                } catch {
                    throw AgentToolError.readFailed(url.path)
                }
                // 期待新建但文件已存在 → 直接失败，不静默覆盖。
                guard !Self.isNewFileMarker(baseHash) else {
                    throw AgentToolError.expectedNewFileButExists(url.path)
                }
                let currentHash = Self.sha256Hex(currentData)
                guard Self.normalizedHash(baseHash) == currentHash else {
                    throw AgentToolError.hashConflict(provided: baseHash, actual: currentHash)
                }
                isNewFile = false
            } else {
                // 期待覆盖旧文件但文件不存在 → 冲突失败。
                guard Self.isNewFileMarker(baseHash) else {
                    throw AgentToolError.hashConflict(provided: baseHash, actual: "(missing)")
                }
                isNewFile = true
            }

            // 父目录必须已存在，不隐式创建目录。
            let parent = url.deletingLastPathComponent()
            var parentIsDirectory: ObjCBool = false
            if !fileManager.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory)
                || !parentIsDirectory.boolValue {
                throw AgentToolError.parentDirectoryMissing(parent.path)
            }

            var warnings: [String] = []
            if !isNewFile, String(data: currentData, encoding: .utf8) == nil {
                warnings.append(LT("Agent", "approval.warn.binary"))
            }
            let diff = AgentSimpleDiff.unified(oldText: String(decoding: currentData, as: UTF8.self),
                                               newText: content)

            let request = AgentApprovalRequest(
                toolName: definition.name,
                kind: .writeFile(path: url.path,
                                 diff: diff.text,
                                 isNewFile: isNewFile),
                warnings: warnings
            )

            context.requestApproval(request) { [weak self] decision in
                guard let self else {
                    completion(.failure(.rejectedByUser))
                    return
                }
                switch decision {
                case .rejected:
                    completion(.failure(.rejectedByUser))
                case .approved:
                    // 批准后写入前重算 hash：文件在等待审批期间被改动则放弃写入。
                    let result = self.performApprovedWrite(url: url,
                                                           baseHash: baseHash,
                                                           expectsNewFile: isNewFile,
                                                           newData: newData)
                    completion(result.map { bytes, isNew in
                        isNew
                            ? LT("Agent", "tool.write_file.result_new", bytes, url.path)
                            : LT("Agent", "tool.write_file.result", bytes, url.path)
                    })
                }
            }
        } catch let toolError as AgentToolError {
            completion(.failure(toolError))
        } catch {
            completion(.failure(.writeFailed(String(describing: error))))
        }
        return nil
    }

    private func performApprovedWrite(url: URL,
                                      baseHash: String,
                                      expectsNewFile: Bool,
                                      newData: Data) -> Result<(bytes: Int, isNew: Bool), AgentToolError> {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        let existsNow = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if expectsNewFile {
            if existsNow {
                return .failure(.changedDuringApproval)
            }
        } else {
            guard existsNow, !isDirectory.boolValue,
                  let currentData = try? Data(contentsOf: url),
                  Self.sha256Hex(currentData) == Self.normalizedHash(baseHash) else {
                return .failure(.changedDuringApproval)
            }
        }
        do {
            try newData.write(to: url, options: .atomic)
        } catch {
            return .failure(.writeFailed(url.path))
        }
        return .success((bytes: newData.count, isNew: expectsNewFile))
    }
}

// MARK: run_command

final class AgentRunCommandTool: AgentBuiltinTool, AgentToolExecuting {
    let requiresApproval = true

    /// 固定超时：60 秒后 SIGTERM，再等 2 秒仍存活则 SIGKILL。
    static let defaultTimeout: TimeInterval = 60
    /// 单路输出累计上限。
    static let maxPipeBytes = 256 * 1024

    let timeout: TimeInterval
    private let sandbox: AgentCommandSandbox

    init(policy: AgentPathPolicy,
         timeout: TimeInterval = AgentRunCommandTool.defaultTimeout,
         executionMode: AgentCommandExecutionMode = .compatible,
         sandboxExecutablePath: String = AgentCommandSandbox.defaultExecutablePath) {
        self.timeout = timeout
        self.sandbox = AgentCommandSandbox(mode: executionMode,
                                           executablePath: sandboxExecutablePath)
        super.init(name: AgentBuiltinToolName.runCommand.rawValue,
                   description: LT("Agent", sandbox.mode == .workspaceIsolated
                                    ? "tool.run_command.desc_isolated"
                                    : "tool.run_command.desc"),
                   parameters: [
                       "type": "object",
                       "properties": [
                           "command": ["type": "string",
                                       "description": "Shell command passed to /bin/zsh -c, run inside the working directory."]
                       ],
                       "required": ["command"]
                   ],
                   policy: policy)
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        do {
            let arguments = try parseArguments(argumentsJSON)
            let command = try stringArgument("command", in: arguments)
            let launchPlan = try sandbox.makeLaunchPlan(command: command, rootURL: policy.rootURL)

            let request = AgentApprovalRequest(
                toolName: definition.name,
                kind: .runCommand(command: command, workingDirectory: policy.rootPath),
                warnings: [LT("Agent", launchPlan.isIsolated
                                ? "approval.warn.command_sandboxed"
                                : "approval.warn.command_env")]
            )

            var launchedHandle: AgentToolCancellable?
            context.requestApproval(request) { [weak self] decision in
                guard let self else {
                    completion(.failure(.rejectedByUser))
                    return
                }
                switch decision {
                case .rejected:
                    completion(.failure(.rejectedByUser))
                case .approved:
                    // 同步审批（如测试/自动批准）时句柄可直接返回；
                    // 异步审批时由 context.registerActiveCancellable 兜底供取消。
                    launchedHandle = self.launch(plan: launchPlan, context: context, completion: completion)
                }
            }
            return launchedHandle
        } catch let toolError as AgentToolError {
            completion(.failure(toolError))
        } catch {
            completion(.failure(.commandLaunchFailed(String(describing: error))))
        }
        return nil
    }

    // MARK: 进程执行

    private final class RunState {
        let lock = NSLock()
        var hasCompleted = false
    }

    private func launch(plan: AgentCommandLaunchPlan,
                        context: AgentToolContext,
                        completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        let process = Process()
        process.executableURL = plan.executableURL
        process.arguments = plan.arguments
        process.currentDirectoryURL = plan.workingDirectoryURL

        // 环境只保留 PATH/HOME/LANG/TMPDIR，不继承其余变量。
        let environment = ProcessInfo.processInfo.environment
        var commandEnvironment = [
            "PATH": environment["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8"
        ]
        if plan.isIsolated {
            commandEnvironment["HOME"] = plan.workingDirectoryURL.path
            commandEnvironment["TMPDIR"] = plan.workingDirectoryURL.path
        } else {
            commandEnvironment["HOME"] = environment["HOME"] ?? policy.rootPath
            commandEnvironment["TMPDIR"] = environment["TMPDIR"] ?? NSTemporaryDirectory()
        }
        process.environment = commandEnvironment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let state = RunState()
        let outputs = OutputCapture(stdout: stdoutPipe, stderr: stderrPipe)
        let readersFinished = DispatchGroup()
        readersFinished.enter()
        readersFinished.enter()

        do {
            try process.run()
        } catch {
            let message = plan.isIsolated
                ? "sandbox-exec failed to start: \(String(describing: error))"
                : String(describing: error)
            completion(.failure(.commandLaunchFailed(message)))
            return nil
        }

        func finish(_ result: Result<String, AgentToolError>) {
            state.lock.lock()
            let firstCompletion = !state.hasCompleted
            state.hasCompleted = true
            state.lock.unlock()
            guard firstCompletion else { return }
            completion(result)
        }

        func terminateProcess() {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        // 超时：先报错终止等待，再杀进程；正常退出路径的 completion 会被 once 标记吞掉。
        let timeoutItem = DispatchWorkItem {
            guard process.isRunning else { return }
            terminateProcess()
            finish(.failure(.commandTimedOut))
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

        // 输出读取（后台线程读到 EOF，避免管道缓冲区塞满导致死锁）。
        let stdoutQueue = DispatchQueue(label: "com.pinbar.agent.stdout", target: .global())
        let stderrQueue = DispatchQueue(label: "com.pinbar.agent.stderr", target: .global())
        stdoutQueue.async {
            outputs.drain(pipe: stdoutPipe)
            readersFinished.leave()
        }
        stderrQueue.async {
            outputs.drain(pipe: stderrPipe)
            readersFinished.leave()
        }

        process.terminationHandler = { [weak self] terminated in
            timeoutItem.cancel()
            readersFinished.notify(queue: .global()) {
                guard let self else {
                    finish(.failure(.commandCancelled))
                    return
                }
                let (stdoutText, stderrText) = outputs.texts()
                let header = LT("Agent", "tool.run_command.result",
                                terminated.terminationStatus, self.policy.rootPath)
                var sections = [header]
                if terminated.terminationReason == .uncaughtSignal {
                    sections.append(LT("Agent", "tool.run_command.signal",
                                       terminated.terminationStatus))
                }
                sections.append(LT("Agent", "tool.run_command.stdout") + "\n" + stdoutText)
                if !stderrText.isEmpty {
                    sections.append(LT("Agent", "tool.run_command.stderr") + "\n" + stderrText)
                }
                let (capped, truncated) = AgentPathPolicy.truncatedText(
                    from: sections.joined(separator: "\n")
                )
                var text = capped
                if truncated {
                    text += "\n" + LT("Agent", "tool.output_truncated")
                }
                finish(.success(text))
            }
        }

        let handle = ProcessCancellable {
            guard process.isRunning else {
                finish(.failure(.commandCancelled))
                return
            }
            terminateProcess()
            finish(.failure(.commandCancelled))
        }
        context.registerActiveCancellable(handle)
        return handle
    }

    /// 两路管道的累计捕获，超出上限后继续读取但不再保存（保证子进程不被阻塞）。
    private final class OutputCapture {
        private let lock = NSLock()
        private var stdoutData = Data()
        private var stderrData = Data()
        private let stdoutHandle: FileHandle
        private let stderrHandle: FileHandle

        init(stdout: Pipe, stderr: Pipe) {
            self.stdoutHandle = stdout.fileHandleForReading
            self.stderrHandle = stderr.fileHandleForReading
        }

        /// 读取到 EOF 为止；EOF 在进程退出（或被杀）后到达。
        func drain(pipe: Pipe) {
            let handle = pipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break } // EOF
                append(chunk, isStdout: handle === stdoutHandle)
            }
        }

        private func append(_ chunk: Data, isStdout: Bool) {
            lock.lock()
            defer { lock.unlock() }
            let cap = AgentRunCommandTool.maxPipeBytes
            if isStdout {
                if stdoutData.count < cap {
                    stdoutData.append(chunk.prefix(cap - stdoutData.count))
                }
            } else if stderrData.count < cap {
                stderrData.append(chunk.prefix(cap - stderrData.count))
            }
        }

        func texts() -> (stdout: String, stderr: String) {
            lock.lock()
            defer { lock.unlock() }
            return (String(decoding: stdoutData, as: UTF8.self),
                    String(decoding: stderrData, as: UTF8.self))
        }
    }

    private final class ProcessCancellable: AgentToolCancellable {
        private let onCancel: () -> Void

        init(_ onCancel: @escaping () -> Void) {
            self.onCancel = onCancel
        }

        func cancel() { onCancel() }
    }
}

// MARK: - 简化 diff

/// 审批展示用的简化 unified diff：裁剪公共前后缀后用一个 hunk 呈现差异。
/// 不追求可回放补丁的精确性，只求审批时一眼看清改了什么。
enum AgentSimpleDiff {
    static func unified(oldText: String,
                        newText: String,
                        contextLines: Int = 3,
                        maxLines: Int = 200) -> (text: String, truncated: Bool) {
        let oldLines = oldText.isEmpty ? [] : splitLines(oldText)
        let newLines = newText.isEmpty ? [] : splitLines(newText)
        if oldLines == newLines {
            return (LT("Agent", "diff.no_changes"), false)
        }

        var prefix = 0
        while prefix < min(oldLines.count, newLines.count),
              oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < min(oldLines.count, newLines.count) - prefix,
              oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        let oldMiddle = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let newMiddle = Array(newLines[prefix..<(newLines.count - suffix)])

        var lines: [String] = ["@@"]
        if prefix > 0 {
            let headStart = max(0, prefix - contextLines)
            for line in oldLines[headStart..<prefix] { lines.append("  " + line) }
        }
        for line in oldMiddle { lines.append("- " + line) }
        for line in newMiddle { lines.append("+ " + line) }
        if suffix > 0 {
            let tailStart = oldLines.count - suffix
            let tailEnd = min(oldLines.count, tailStart + contextLines)
            for line in oldLines[tailStart..<tailEnd] { lines.append("  " + line) }
        }
        lines.append("@@ -\(oldLines.count) +\(newLines.count)")

        var truncated = false
        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            lines.append(LT("Agent", "diff.truncated", maxLines))
            truncated = true
        }
        return (lines.joined(separator: "\n"), truncated)
    }

    private static func splitLines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        if lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines
    }
}
