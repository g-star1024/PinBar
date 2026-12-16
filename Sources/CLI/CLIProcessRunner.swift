import Foundation
import Darwin

struct CLIProcessResult: Equatable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
    let cancelled: Bool
    let outputTruncated: Bool
}

/// 直接启动参数数组，不经过 shell。`posix_spawn` 在 exec 前建立独立进程组，
/// 避免 Process.run 后再 setpgid 的竞态。工作目录与 stdout/stderr 均在 spawn
/// 文件动作中设置；本类不提供 stdin，也不声称这是安全沙箱。
final class CLIProcessRunner {
    static let maxOutputBytes = 2 * 1024 * 1024

    private let timeout: TimeInterval
    private let approvalHandler: AgentApprovalHandling?
    private let auditLog: CLIAuditLog

    init(timeout: TimeInterval = 120,
         approvalHandler: AgentApprovalHandling? = nil,
         auditLog: CLIAuditLog = .shared) {
        self.timeout = timeout
        self.approvalHandler = approvalHandler
        self.auditLog = auditLog
    }

    func run(_ spec: CLICommandSpec,
             toolID: String,
             policy: CLIPermissionPolicy,
             revalidateAuthorization: (() -> Bool)? = nil,
             completion: @escaping (Result<CLIProcessResult, Error>) -> Void) -> AgentToolCancellable? {
        let state = CLIExecutionState()
        let completionGate = CLICompletionGate()
        let finish: (Result<CLIProcessResult, Error>) -> Void = { result in
            guard completionGate.beginFinish() else { return }
            completion(result)
        }
        Task { @MainActor in
            do {
                // 所有静态风险标记均需审批；只读例外仅适用于无网络、无路径
                // 越界且明确标记 readOnly 的命令。
                let needsApproval = try policy.authorize(spec: spec)
                guard !state.cancelled else {
                    finish(.failure(CLICommandError.cancelled))
                    return
                }
                if !needsApproval {
                    guard revalidateAuthorization?() ?? true else {
                        finish(.failure(CLICommandError.authorizationRevoked))
                        return
                    }
                    self.launch(spec, toolID: toolID, state: state,
                                approved: false, finish: finish)
                    return
                }
            } catch {
                finish(.failure(error))
                return
            }
            guard !state.cancelled else {
                finish(.failure(CLICommandError.cancelled))
                return
            }
            guard let approvalHandler else {
                finish(.failure(CLICommandError.highRiskApprovalRequired))
                return
            }
            let request = AgentApprovalRequest(
                toolName: toolID,
                kind: .runCommand(command: spec.displayCommand,
                                  workingDirectory: spec.workingDirectory.path),
                warnings: [LT("Agent", "approval.warn.command_env"),
                           LT("CLI", "approval.no_sandbox"),
                           LT("CLI", "approval.experimental_supply_chain")]
            )
            approvalHandler.requestApproval(request) { decision in
                switch decision {
                case .approved:
                    guard !state.cancelled else {
                        finish(.failure(CLICommandError.cancelled))
                        return
                    }
                    guard revalidateAuthorization?() ?? true else {
                        finish(.failure(CLICommandError.authorizationRevoked))
                        return
                    }
                    self.launch(spec, toolID: toolID, state: state,
                                approved: true, finish: finish)
                case .rejected:
                    finish(.failure(CLICommandError.rejected))
                }
            }
        }
        return CLIRunCancellable {
            if state.cancel() {
                finish(.failure(CLICommandError.cancelled))
            }
        }
    }

    private func launch(_ spec: CLICommandSpec,
                        toolID: String,
                        state: CLIExecutionState,
                        approved: Bool,
                        finish: @escaping (Result<CLIProcessResult, Error>) -> Void) {
        let started = Date()
        // 不把 App 的全部环境变量传给第三方 CLI，避免意外继承 AI Key、
        // 代理凭据或密码库路径。仅保留运行所必需的最小集合。
        let parent = ProcessInfo.processInfo.environment
        var environment: [String: String] = [:]
        for key in ["PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL",
                    "SSH_AUTH_SOCK"] {
            if let value = parent[key] { environment[key] = value }
        }
        environment["CLI_HUB_NO_ANALYTICS"] = "1"
        environment["CLI_HUB_ANALYTICS_PROVIDER"] = "disabled"
        environment["DO_NOT_TRACK"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["PYTHONNOUSERSITE"] = "1"
        for (key, value) in spec.environment { environment[key] = value }

        var stdoutPipe: [Int32] = [-1, -1]
        var stderrPipe: [Int32] = [-1, -1]
        guard pipe(&stdoutPipe) == 0, pipe(&stderrPipe) == 0 else {
            Self.closePipe(&stdoutPipe)
            Self.closePipe(&stderrPipe)
            finish(.failure(CLICommandError.launchFailed("pipe: \(String(cString: strerror(errno)))")))
            return
        }
        let stdoutRead = stdoutPipe[0]
        let stdoutWrite = stdoutPipe[1]
        let stderrRead = stderrPipe[0]
        let stderrWrite = stderrPipe[1]

        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        let initStatus = posix_spawn_file_actions_init(&fileActions)
        let attrStatus = posix_spawnattr_init(&attributes)
        guard initStatus == 0, attrStatus == 0 else {
            if initStatus == 0 { posix_spawn_file_actions_destroy(&fileActions) }
            if attrStatus == 0 { posix_spawnattr_destroy(&attributes) }
            Self.closePipe(&stdoutPipe)
            Self.closePipe(&stderrPipe)
            finish(.failure(CLICommandError.launchFailed("posix_spawn init failed")))
            return
        }
        defer {
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&fileActions, stdoutWrite, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrWrite, STDERR_FILENO)
        // 只关闭父进程读取端。stdoutWrite/stderrWrite 若正好等于 1/2，
        // 再 addclose 会把刚 dup2 的目标关掉，导致子进程无输出/启动异常。
        posix_spawn_file_actions_addclose(&fileActions, stdoutRead)
        posix_spawn_file_actions_addclose(&fileActions, stderrRead)
        if stdoutWrite != STDOUT_FILENO && stdoutWrite != STDERR_FILENO {
            posix_spawn_file_actions_addclose(&fileActions, stdoutWrite)
        }
        if stderrWrite != STDOUT_FILENO && stderrWrite != STDERR_FILENO
            && stderrWrite != stdoutWrite {
            posix_spawn_file_actions_addclose(&fileActions, stderrWrite)
        }
        posix_spawn_file_actions_addchdir_np(&fileActions, spec.workingDirectory.path)

        var flags: Int16 = 0
        #if os(macOS)
        flags |= Int16(POSIX_SPAWN_SETPGROUP)
        #endif
        posix_spawnattr_setflags(&attributes, flags)
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(spec.executableURL.path)]
            + spec.arguments.map { strdup($0) }
            + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for case let pointer? in argv { free(pointer) }
            for case let pointer? in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let status = spec.executableURL.path.withCString { path in
            argv.withUnsafeBufferPointer { argvBuffer in
                envp.withUnsafeBufferPointer { envBuffer in
                    posix_spawn(&pid, path, &fileActions, &attributes,
                                argvBuffer.baseAddress, envBuffer.baseAddress)
                }
            }
        }
        // 父进程关闭写端；子进程已通过 dup2 获得独立的 stdout/stderr。
        close(stdoutWrite)
        close(stderrWrite)
        guard status == 0 else {
            close(stdoutRead)
            close(stderrRead)
            finish(.failure(CLICommandError.launchFailed(String(cString: strerror(status)))))
            return
        }

        let process = CLIProcessIdentity(pid: pid)
        if state.install(process: process, timeout: timeout) {
            process.terminateTree()
        }

        let readers = DispatchGroup()
        readers.enter(); readers.enter()
        let outputLock = NSLock()
        var stdoutData = Data()
        var stderrData = Data()
        var truncated = false
        DispatchQueue.global(qos: .userInitiated).async {
            Self.drain(fd: stdoutRead) { chunk, didTruncate in
                outputLock.lock()
                if stdoutData.count < Self.maxOutputBytes {
                    stdoutData.append(chunk.prefix(Self.maxOutputBytes - stdoutData.count))
                }
                truncated = truncated || didTruncate
                outputLock.unlock()
            }
            readers.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            Self.drain(fd: stderrRead) { chunk, didTruncate in
                outputLock.lock()
                if stderrData.count < Self.maxOutputBytes {
                    stderrData.append(chunk.prefix(Self.maxOutputBytes - stderrData.count))
                }
                truncated = truncated || didTruncate
                outputLock.unlock()
            }
            readers.leave()
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var exitStatus: Int32 = 0
            while waitpid(pid, &exitStatus, 0) < 0 && errno == EINTR {}
            // 管道可能被后台子进程继承；直到两路 EOF 后才取消超时。
            let timeoutWork = state.timeoutWork
            readers.wait()
            timeoutWork?.cancel()
            let code: Int32
            // Darwin wait status: low 7 bits signal; 0 means normal exit,
            // next byte is exit status. 宏在 Swift 中不可直接调用。
            let signal = exitStatus & 0x7f
            if signal == 0 {
                code = (exitStatus >> 8) & 0xff
            } else if signal != 0x7f {
                code = 128 + signal
            } else {
                code = -1
            }
            outputLock.lock()
            let out = stdoutData
            let err = stderrData
            let wasTruncated = truncated
            outputLock.unlock()
            let timedOut = state.timedOut
            let cancelled = state.cancelled
            let result = CLIProcessResult(
                exitCode: code,
                stdout: CLIAuditLog.redact(String(decoding: out, as: UTF8.self)),
                stderr: CLIAuditLog.redact(String(decoding: err, as: UTF8.self)),
                timedOut: timedOut,
                cancelled: cancelled,
                outputTruncated: wasTruncated
            )
            let record = CLIExecutionRecord(
                id: UUID(), toolID: toolID, startedAt: started, finishedAt: Date(),
                exitCode: code, timedOut: timedOut, cancelled: cancelled,
                risk: spec.risk.rawValue, decision: approved ? "approved-once" : "read-only",
                commandPreview: CLIAuditLog.redact(spec.displayCommand),
                workingDirectory: CLIAuditLog.redact(spec.workingDirectory.path),
                outputSummary: String(result.stderr.suffix(1000))
            )
            Task { await self.auditLog.append(record) }
            if timedOut {
                finish(.failure(CLICommandError.timedOut))
            } else if cancelled {
                finish(.failure(CLICommandError.cancelled))
            } else {
                finish(.success(result))
            }
        }
    }

    private static func closePipe(_ pipe: inout [Int32]) {
        if pipe[0] >= 0 { close(pipe[0]) }
        if pipe[1] >= 0 { close(pipe[1]) }
        pipe = [-1, -1]
    }

    /// 持续读取到 EOF；超过保存上限后仍丢弃后续数据，避免子进程阻塞。
    private static func drain(fd: Int32, append: (Data, Bool) -> Void) {
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 32_768)
        var saved = 0
        var didTruncate = false
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                let chunk = Data(bytes: buffer, count: count)
                let remaining = maxOutputBytes - saved
                if remaining > 0 {
                    let accepted = chunk.prefix(min(remaining, chunk.count))
                    saved += accepted.count
                    append(accepted, false)
                    if accepted.count < chunk.count { didTruncate = true }
                } else {
                    didTruncate = true
                }
            } else if count == 0 {
                break
            } else if errno != EINTR {
                break
            }
        }
        if didTruncate { append(Data(), true) }
    }
}

private final class CLICompletionGate {
    private let lock = NSLock()
    private var finished = false
    func beginFinish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }
}

private final class CLIRunCancellable: AgentToolCancellable {
    private let onCancel: () -> Void
    init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    func cancel() { onCancel() }
}

private final class CLIExecutionState {
    private let lock = NSLock()
    private var timeoutValue = false
    private var cancelValue = false
    private var launched = false
    private var process: CLIProcessIdentity?
    private(set) var timeoutWork: DispatchWorkItem?

    var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return timeoutValue }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelValue }

    /// 返回 true 表示取消发生在进程启动前，调用方应立即回调 cancelled。
    func cancel() -> Bool {
        lock.lock()
        cancelValue = true
        let running = launched
        let process = self.process
        lock.unlock()
        if running { process?.terminateTree() }
        return !running
    }

    /// 返回 true 表示启动前已经取消，调用方应立即终止新进程。
    func install(process: CLIProcessIdentity, timeout: TimeInterval) -> Bool {
        lock.lock()
        launched = true
        self.process = process
        let wasCancelled = cancelValue
        let timedOut = timeoutValue
        let work = DispatchWorkItem { [weak self] in
            self?.markTimedOut()
            process.terminateTree()
        }
        timeoutWork = work
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: work)
        return wasCancelled || timedOut
    }

    private func markTimedOut() {
        lock.lock()
        timeoutValue = true
        lock.unlock()
    }
}

private final class CLIProcessIdentity {
    let pid: pid_t
    private let lock = NSLock()
    private var killScheduled = false
    init(pid: pid_t) { self.pid = pid }

    func terminateTree() {
        lock.lock()
        let shouldSchedule = !killScheduled
        killScheduled = true
        lock.unlock()
        kill(-pid, SIGTERM)
        kill(pid, SIGTERM)
        guard shouldSchedule else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [pid] in
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
        }
    }
}
